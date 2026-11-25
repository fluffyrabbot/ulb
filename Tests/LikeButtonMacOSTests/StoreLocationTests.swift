import Foundation
import Testing
@testable import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS

/// Settings of their own in a temporary directory, removed when the test ends.
final class TemporarySettings {
    let directory: URL
    let settings: HostSettingsStore

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonLocationTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settings = HostSettingsStore(file: directory.appending(path: "settings.json"))
    }

    func setting(arguments: [String] = [], environment: [String: String] = [:]) -> StoreLocationSetting {
        StoreLocationSetting(settings: settings, arguments: arguments, environment: environment)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite struct StoreLocationTests {
    @Test func theEnvironmentThenTheLaunchArgumentComeBeforeWhatIsKept() throws {
        let temporary = try TemporarySettings()
        try temporary.settings.mutate { $0.storeDirectory = "/tmp/kept" }
        let launchArguments = ["ulb", "-\(StoreLocation.launchArgumentKey)", "/tmp/from-argument"]
        #expect(StoreLocation.directory(environment: [:], arguments: launchArguments).path(percentEncoded: false) == "/tmp/from-argument/")
        #expect(temporary.setting(arguments: launchArguments, environment: [:]).resolve() == .found(URL(fileURLWithPath: "/tmp/from-argument", isDirectory: true)))

        let environment = [StoreLocation.environmentKey: "/tmp/from-environment"]
        #expect(temporary.setting(arguments: launchArguments, environment: environment).resolve() == .found(URL(fileURLWithPath: "/tmp/from-environment", isDirectory: true)))
        #expect(StoreLocation.directory(environment: environment, arguments: launchArguments).path(percentEncoded: false) == "/tmp/from-environment/")
        #expect(temporary.settings.resolvedStoreDirectory(environment: [:], arguments: []).path(percentEncoded: false) == "/tmp/kept/")
    }

    @Test func aFirstRunKeepsANewStoreInTheHomeFolderWithoutLookingInDownloads() throws {
        let temporary = try TemporarySettings()
        let setting = temporary.setting()

        #expect(setting.resolve() == .found(StoreLocation.defaultDirectory))
        #expect(temporary.settings.read().storeDirectory == StoreLocation.comparablePath(of: StoreLocation.defaultDirectory))
        // Once kept, the folder stays where it is whatever the standard place becomes.
        #expect(setting.resolve() == .found(StoreLocation.defaultDirectory))
    }

    @Test func aKeptFolderIsUsedAndBookmarked() throws {
        let temporary = try TemporaryStore()
        let settings = try TemporarySettings()
        let setting = settings.setting()
        try setting.keep(temporary.store.rootDirectory)

        #expect(setting.resolve().directory.standardizedFileURL == temporary.store.rootDirectory.standardizedFileURL)
        #expect(settings.settings.read().storeDirectoryBookmark != nil)
    }

    @Test func aFolderThatCannotBeKeptIsSaidToAndTheSettingsAreLeftAsTheyAre() throws {
        let temporary = try TemporaryStore()
        let settings = try TemporarySettings()
        let unreadable = Data("{ not json".utf8)
        try FileManager.default.createDirectory(at: settings.settings.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try unreadable.write(to: settings.settings.file)

        #expect(throws: (any Error).self) { try settings.setting().keep(temporary.store.rootDirectory) }
        #expect(try Data(contentsOf: settings.settings.file) == unreadable)
    }

    @Test func aKeptFolderMovedInTheFinderIsFoundByItsBookmark() throws {
        let temporary = try TemporaryStore()
        let settings = try TemporarySettings()
        let setting = settings.setting()
        try setting.keep(temporary.store.rootDirectory)
        let renamed = temporary.directory.appending(path: "renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: temporary.store.rootDirectory, to: renamed)

        let found = setting.resolve()
        #expect(StoreLocation.comparablePath(of: found.directory) == StoreLocation.comparablePath(of: renamed.resolvingSymlinksInPath()))
        #expect(settings.settings.read().storeDirectory == StoreLocation.comparablePath(of: found.directory))
    }

    @Test func aKeptFolderThatIsNotThereIsMissingAndNotMadeAgain() throws {
        let temporary = try TemporaryStore()
        let settings = try TemporarySettings()
        let unplugged = temporary.directory.appending(path: "Unplugged/Likes", directoryHint: .isDirectory)
        try settings.settings.mutate { $0.storeDirectory = unplugged.path(percentEncoded: false) }

        #expect(settings.setting().resolve() == .missing(unplugged))
        #expect(!FileManager.default.fileExists(atPath: unplugged.path(percentEncoded: false)))
    }

    @Test func aStandardFolderThatIsNotThereIsMadeAgain() throws {
        let settings = try TemporarySettings()
        try settings.settings.mutate { $0.storeDirectory = StoreLocation.comparablePath(of: StoreLocation.defaultDirectory) }
        if !FileManager.default.fileExists(atPath: StoreLocation.defaultDirectory.path(percentEncoded: false)) {
            #expect(settings.setting().resolve() == .found(URL(fileURLWithPath: StoreLocation.comparablePath(of: StoreLocation.defaultDirectory), isDirectory: true)))
        }
        #expect(StoreLocation.isStandard(StoreLocation.defaultDirectory))
    }

    @Test func aFolderInTheTrashIsNotFollowed() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(StoreLocationSetting.isInTrash(home.appending(path: ".Trash/Universal Like Button", directoryHint: .isDirectory)))
        #expect(StoreLocationSetting.isInTrash(URL(fileURLWithPath: "/Volumes/Archive/.Trashes/501/Likes", isDirectory: true)))
        #expect(!StoreLocationSetting.isInTrash(home.appending(path: "Universal Like Button", directoryHint: .isDirectory)))
    }

    @Test func choosingAFolderIsJudgedByWhatItHolds() throws {
        let temporary = try TemporaryStore()
        let current = temporary.store.rootDirectory
        #expect(StoreLocationChange.of(chosen: current, current: current) == .unchanged)
        #expect(StoreLocationChange.of(chosen: current.appending(path: "❤️ Love"), current: current) == .insideStore)

        let empty = temporary.directory.appending(path: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        #expect(StoreLocationChange.of(chosen: empty, current: current) == .empty(empty))

        let other = ItemStore(rootDirectory: temporary.directory.appending(path: "other store", directoryHint: .isDirectory))
        try other.prepareReactions()
        #expect(StoreLocationChange.of(chosen: other.rootDirectory, current: current) == .existingStore(other.rootDirectory))

        // The temporary folder holds the store, the empty folder and the other store.
        #expect(
            StoreLocationChange.of(chosen: temporary.directory, current: current)
                == .holdsOtherFiles(proposed: temporary.directory.appending(path: "Universal Like Button", directoryHint: .isDirectory))
        )
    }

    @Test @MainActor func theGeneralPaneSaysWhereTheItemsAreKept() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let inHome = StoreLocationController(directory: home.appending(path: "Universal Like Button", directoryHint: .isDirectory)) {}
        #expect(inHome.displayedPath == "~/Universal Like Button")
        #expect(!inHome.isInGuardedFolder)
        let inDocuments = StoreLocationController(directory: home.appending(path: "Documents/Likes", directoryHint: .isDirectory)) {}
        #expect(inDocuments.isInGuardedFolder)
    }
}
