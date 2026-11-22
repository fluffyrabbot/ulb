import Foundation
import Testing
@testable import LikeButtonCore
@testable import LikeButtonMacOS

/// Preferences of their own, in a suite removed when the test ends.
final class TemporaryPreferences {
    let suiteName = "LikeButtonTests-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    func setting(environment: [String: String] = [:]) -> StoreLocationSetting {
        StoreLocationSetting(defaults: defaults, domainName: suiteName, environment: environment)
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }
}

@Suite struct StoreLocationTests {
    @Test func theEnvironmentThenTheLaunchArgumentComeBeforeWhatIsKept() throws {
        let preferences = try TemporaryPreferences()
        preferences.defaults.set("/tmp/kept", forKey: StoreLocation.launchArgumentKey)
        #expect(StoreLocation.directory(environment: [:], defaults: preferences.defaults).path(percentEncoded: false) == "/tmp/kept/")

        let environment = [StoreLocation.environmentKey: "/tmp/from-environment"]
        #expect(preferences.setting(environment: environment).resolve() == .found(URL(fileURLWithPath: "/tmp/from-environment", isDirectory: true)))
        #expect(StoreLocation.directory(environment: environment, defaults: preferences.defaults).path(percentEncoded: false) == "/tmp/from-environment/")
    }

    @Test func aFirstRunKeepsANewStoreInTheHomeFolderWithoutLookingInDownloads() throws {
        let preferences = try TemporaryPreferences()
        let setting = preferences.setting()

        #expect(setting.resolve() == .found(StoreLocation.defaultDirectory))
        #expect(preferences.defaults.string(forKey: StoreLocation.launchArgumentKey) == StoreLocation.comparablePath(of: StoreLocation.defaultDirectory))
        // Once kept, the folder stays where it is whatever the standard place becomes.
        #expect(setting.resolve() == .found(StoreLocation.defaultDirectory))
    }

    @Test func aKeptFolderIsUsedAndBookmarked() throws {
        let temporary = try TemporaryStore()
        let preferences = try TemporaryPreferences()
        let setting = preferences.setting()
        setting.keep(temporary.store.rootDirectory)

        #expect(setting.resolve().directory.standardizedFileURL == temporary.store.rootDirectory.standardizedFileURL)
        #expect(preferences.defaults.data(forKey: StoreLocationSetting.bookmarkKey) != nil)
    }

    @Test func aKeptFolderMovedInTheFinderIsFoundByItsBookmark() throws {
        let temporary = try TemporaryStore()
        let preferences = try TemporaryPreferences()
        let setting = preferences.setting()
        setting.keep(temporary.store.rootDirectory)
        let renamed = temporary.directory.appending(path: "renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: temporary.store.rootDirectory, to: renamed)

        let found = setting.resolve()
        #expect(StoreLocation.comparablePath(of: found.directory) == StoreLocation.comparablePath(of: renamed.resolvingSymlinksInPath()))
        #expect(preferences.defaults.string(forKey: StoreLocation.launchArgumentKey) == StoreLocation.comparablePath(of: found.directory))
    }

    @Test func aKeptFolderThatIsNotThereIsMissingAndNotMadeAgain() throws {
        let temporary = try TemporaryStore()
        let preferences = try TemporaryPreferences()
        let unplugged = temporary.directory.appending(path: "Unplugged/Likes", directoryHint: .isDirectory)
        preferences.defaults.set(unplugged.path(percentEncoded: false), forKey: StoreLocation.launchArgumentKey)

        #expect(preferences.setting().resolve() == .missing(unplugged))
        #expect(!FileManager.default.fileExists(atPath: unplugged.path(percentEncoded: false)))
    }

    @Test func aStandardFolderThatIsNotThereIsMadeAgain() throws {
        let preferences = try TemporaryPreferences()
        preferences.defaults.set(StoreLocation.comparablePath(of: StoreLocation.earlierDirectory), forKey: StoreLocation.launchArgumentKey)
        if !FileManager.default.fileExists(atPath: StoreLocation.earlierDirectory.path(percentEncoded: false)) {
            #expect(preferences.setting().resolve() == .found(URL(fileURLWithPath: StoreLocation.comparablePath(of: StoreLocation.earlierDirectory), isDirectory: true)))
        }
        #expect(StoreLocation.isStandard(StoreLocation.earlierDirectory))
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
