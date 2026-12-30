// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import Observation
import OSLog

/// What choosing a folder for the store would do, judged from the folder chosen and the
/// store's folder as it is.
enum StoreLocationChange: Equatable {
    /// The folder chosen is the store's folder.
    case unchanged
    /// The folder chosen is in the store, where it would be read as a reaction.
    case insideStore
    /// The folder chosen holds other files, every one of which the store would read as
    /// an item or a reaction; the store is offered a folder of its own inside it.
    case holdsOtherFiles(proposed: URL)
    /// The folder chosen holds a store already, which is used as it is.
    case unsafeDirectory
    case existingStore(URL)
    /// The folder chosen holds nothing: the items can be moved into it, or a new
    /// store made there.
    case empty(URL)

    static func of(chosen: URL, current: URL) -> StoreLocationChange {
        let chosenPath = StoreLocation.comparablePath(of: chosen)
        let currentPath = StoreLocation.comparablePath(of: current)
        guard StoreLocation.isSelectableDirectory(chosen) else { return .unsafeDirectory }
        if chosenPath == currentPath { return .unchanged }
        if chosenPath.hasPrefix(currentPath + "/") { return .insideStore }
        switch StoreFolderContents.of(chosen) {
        case .empty: return .empty(chosen)
        case .store: return .existingStore(chosen)
        case .other:
            return .holdsOtherFiles(proposed: chosen.appending(path: StoreLocation.defaultDirectoryName, directoryHint: .isDirectory))
        }
    }
}

/// The store's folder as the General pane shows it, and switching or moving to another.
///
/// A change persists to `settings.json` and switches the running application's store
/// in-process without terminating or spawning a shell; the browser's host reads
/// `settings.json` per request, so it saves into the new folder immediately.
@MainActor
@Observable
final class StoreLocationController {
    static let folderTitle = String(localized: "Archive folder", bundle: .module)
    static let finderTitle = String(localized: "Show in Finder", bundle: .module)

    /// The folder the running application keeps its items in.
    private(set) var directory: URL
    /// Whether the items are being moved to another folder.
    private(set) var isMoving = false

    @ObservationIgnored private let setting: StoreLocationSetting
    @ObservationIgnored private let desktop: Desktop
    @ObservationIgnored var switchStore: @MainActor (URL) -> Void
    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "store")

    init(
        directory: URL,
        setting: StoreLocationSetting = StoreLocationSetting(),
        desktop: Desktop = .live,
        switchStore: @escaping @MainActor (URL) -> Void = { _ in }
    ) {
        self.directory = directory
        self.setting = setting
        self.desktop = desktop
        self.switchStore = switchStore
    }

    func setDirectory(_ directory: URL) {
        self.directory = directory
    }

    /// The folder as a person reads its path: from the home folder, with a tilde.
    var displayedPath: String {
        (StoreLocation.comparablePath(of: directory) as NSString).abbreviatingWithTildeInPath
    }

    /// Whether the folder is in one macOS guards, the Desktop, the Documents folder or
    /// a synchronised one such as iCloud Drive, which a browser saving there is asked
    /// for access to. The Downloads folder is guarded too, but a browser has that access.
    var isInGuardedFolder: Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let guarded = ["Desktop", "Documents", "Library/Mobile Documents", "Library/CloudStorage"]
            .map { StoreLocation.comparablePath(of: home.appending(path: $0, directoryHint: .isDirectory)) }
        let path = StoreLocation.comparablePath(of: directory)
        return guarded.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    func showInFinder() {
        desktop.revealInFinder([directory])
    }

    /// Asks for a folder, then for what to do with the items, and does it.
    func chooseFolder() {
        guard !isMoving, let chosen = desktop.chooseFolder(directory.deletingLastPathComponent()) else { return }
        apply(chosen)
    }

    private func apply(_ chosen: URL) {
        switch StoreLocationChange.of(chosen: chosen, current: directory) {
        case .unsafeDirectory:
            StoreFolderPanel.tell(String(localized: "That folder cannot hold the store.", bundle: .module), String(localized: "Choose a writable folder outside system directories and symbolic links.", bundle: .module))
        case .unchanged:
            return
        case .insideStore:
            StoreFolderPanel.tell(
                String(localized: "That folder is inside the folder your items are kept in.", bundle: .module),
                String(localized: "Choose a folder outside \(displayedPath).", bundle: .module)
            )
        case .holdsOtherFiles(let proposed):
            guard StoreFolderPanel.confirmsFolderInside(chosen, proposed: proposed) else { return }
            do {
                try StoreLocation.createStoreDirectory(proposed)
            } catch {
                StoreFolderPanel.tell(String(localized: "The folder could not be made.", bundle: .module), error.localizedDescription)
                return
            }
            if case .holdsOtherFiles = StoreLocationChange.of(chosen: proposed, current: directory) {
                StoreFolderPanel.tell(
                    String(localized: "“\(proposed.lastPathComponent)” in that folder holds other files too.", bundle: .module),
                    String(localized: "Choose an empty folder, or one that already holds your items.", bundle: .module)
                )
                return
            }
            apply(proposed)
        case .existingStore(let store):
            guard StoreFolderPanel.confirmsExistingStore(store, current: displayedPath) else { return }
            keepAndSwitch(store, expecting: .store)
        case .empty(let destination):
            switch StoreFolderPanel.choiceForEmptyFolder(destination, current: displayedPath) {
            case .move:
                move(to: destination)
            case .startEmpty:
                keepAndSwitch(destination, expecting: .empty)
            case .cancel:
                return
            }
        }
    }

    /// Notes `destination` as the store's folder and switches the running application to it.
    private func keepAndSwitch(_ destination: URL, expecting contents: StoreFolderContents) {
        guard StoreLocation.isSelectableDirectory(destination), StoreFolderContents.of(destination) == contents else {
            StoreFolderPanel.tell(String(localized: "That folder changed while it was being selected.", bundle: .module), String(localized: "Choose the folder again.", bundle: .module))
            return
        }
        do {
            try setting.keep(destination)
        } catch {
            StoreFolderPanel.tell(String(localized: "That folder could not be noted in the settings.", bundle: .module), error.localizedDescription)
            return
        }
        directory = destination
        switchStore(destination)
    }

    private func move(to destination: URL) {
        isMoving = true
        let store = ItemStore(rootDirectory: directory)
        Task {
            let outcome: Result<Void, any Error> = await Task.detached {
                Result { try store.move(to: destination) }
            }.value
            isMoving = false
            switch outcome {
            case .success:
                do {
                    try setting.keep(destination)
                    directory = destination
                    switchStore(destination)
                } catch {
                    Self.logger.error("The store's new folder could not be kept: \(String(describing: error), privacy: .public)")
                    directory = destination
                    switchStore(destination)
                    StoreFolderPanel.tell(
                        String(localized: "Your items were moved to “\(destination.lastPathComponent)”, but that folder could not be noted in the settings.", bundle: .module),
                        String(localized: "\(error.localizedDescription) It is used until the application quits; when it next opens, choose that folder.", bundle: .module)
                    )
                }
            case .failure(let error):
                Self.logger.error("The store could not be moved: \(String(describing: error), privacy: .public)")
                StoreFolderPanel.tell(
                    String(localized: "Your items could not be moved.", bundle: .module),
                    "\(error.localizedDescription)"
                )
            }
        }
    }
}

/// The panels by which a folder for the store is chosen.
@MainActor
enum StoreFolderPanel {
    enum EmptyFolderChoice { case move, startEmpty, cancel }

    /// A folder the person chooses, or nil when they cancel.
    static func chosenFolder(startingAt directory: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose", bundle: .module)
        panel.message = String(localized: "Choose the folder to keep your items in.", bundle: .module)
        panel.directoryURL = directory
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func confirmsFolderInside(_ chosen: URL, proposed: URL) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "“\(chosen.lastPathComponent)” holds other files.", bundle: .module)
        alert.informativeText = String(localized: "Every file and folder in it would be read as an item or a reaction. Keep your items in a folder named “\(proposed.lastPathComponent)” inside it?", bundle: .module)
        alert.addButton(withTitle: String(localized: "Use a Folder Inside It", bundle: .module))
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func confirmsExistingStore(_ store: URL, current: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "“\(store.lastPathComponent)” already holds reactions and items.", bundle: .module)
        alert.informativeText = String(localized: "Use them in place of those in \(current)? The items in each folder stay where they are.", bundle: .module)
        alert.addButton(withTitle: String(localized: "Use This Folder", bundle: .module))
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func choiceForEmptyFolder(_ destination: URL, current: String) -> EmptyFolderChoice {
        let alert = NSAlert()
        alert.messageText = String(localized: "Move your items to “\(destination.lastPathComponent)”?", bundle: .module)
        alert.informativeText = String(localized: "Every reaction and item in \(current) is moved there. To leave them where they are, start with no items in the new folder.", bundle: .module)
        alert.addButton(withTitle: String(localized: "Move Items", bundle: .module))
        alert.addButton(withTitle: String(localized: "Start with No Items", bundle: .module))
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .move
        case .alertSecondButtonReturn: return .startEmpty
        default: return .cancel
        }
    }

    static func tell(_ message: String, _ information: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = information
        alert.runModal()
    }

    /// The store's folder once the person is asked what to do about a chosen folder
    /// that is not there: look again, choose another, or quit (nil).
    static func directoryForMissingStore(_ missing: URL, setting: StoreLocationSetting) -> URL? {
        NSApplication.shared.activateRegardless()
        while true {
            let alert = NSAlert()
            alert.messageText = String(localized: "The folder your items are kept in cannot be found.", bundle: .module)
            alert.informativeText = String(localized: "\((StoreLocation.comparablePath(of: missing) as NSString).abbreviatingWithTildeInPath) is not there. If it is on a disk that is not connected, connect the disk and try again.", bundle: .module)
            alert.addButton(withTitle: String(localized: "Try Again", bundle: .module))
            alert.addButton(withTitle: String(localized: "Choose Folder…", bundle: .module))
            alert.addButton(withTitle: String(localized: "Quit", bundle: .module))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                if case .found(let directory) = setting.resolve() { return directory }
            case .alertSecondButtonReturn:
                guard let chosen = chosenFolder(startingAt: nil) else { continue }
                guard StoreLocation.isSelectableDirectory(chosen) else { tell(String(localized: "Choose another folder.", bundle: .module), String(localized: "This location cannot hold the store.", bundle: .module)); continue }
                var directory = chosen
                if case .holdsOtherFiles(let proposed) = StoreLocationChange.of(chosen: chosen, current: missing) {
                    guard confirmsFolderInside(chosen, proposed: proposed) else { continue }
                    do { try StoreLocation.createStoreDirectory(proposed) }
                    catch { tell(String(localized: "The folder could not be made.", bundle: .module), error.localizedDescription); continue }
                    guard StoreLocation.isSelectableDirectory(proposed), StoreFolderContents.of(proposed) != .other else { continue }
                    directory = proposed
                }
                do {
                    try setting.keep(directory)
                } catch {
                    tell(
                        String(localized: "That folder could not be noted in the settings.", bundle: .module),
                        String(localized: "\(error.localizedDescription) It is used until the application quits, and asked for again when it next opens.", bundle: .module)
                    )
                }
                return directory
            default:
                return nil
            }
        }
    }
}
