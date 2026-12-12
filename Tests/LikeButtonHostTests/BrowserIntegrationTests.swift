import Foundation
import LikeButtonCore
import Testing
@testable import LikeButtonHost
#if canImport(CryptoKit)
import CryptoKit
#endif

@Suite struct BrowserIntegrationTests {
    /// `BrowserExtension/` at the root of the repository.
    private var extensionDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BrowserExtension", directoryHint: .isDirectory)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    #if canImport(CryptoKit)
    /// The identifier is the same constant on every platform, so it is enough to derive
    /// it where the system has the hash it is made with.
    @Test func theExtensionIdentifierIsTheOneItsKeyGives() throws {
        let manifestData = try Data(contentsOf: extensionDirectory.appending(path: "manifest.json"))
        let manifest = try #require(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let encodedKey = try #require(manifest["key"] as? String)
        let key = try #require(Data(base64Encoded: encodedKey))
        let identifier = SHA256.hash(data: key).prefix(16)
            .flatMap { [$0 >> 4, $0 & 0x0F] }
            .map { String(UnicodeScalar(UInt8(ascii: "a") + $0)) }
            .joined()
        #expect(identifier == BrowserIntegration.extensionIdentifier)
    }
    #endif

    /// The Swift constants must name the host the extension's own files define.
    @Test func constantsMatchTheExtensionsFiles() throws {
        let protocolSource = try String(contentsOf: extensionDirectory.appending(path: "protocol.js"), encoding: .utf8)
        #expect(protocolSource.contains(#"export const HOST_NAME = "\#(BrowserIntegration.hostName)";"#))
        #expect(BrowserIntegration.hostName.wholeMatch(of: /[a-z0-9_]+(\.[a-z0-9_]+)*/) != nil)
    }

    @Test func manifestAllowsOnlyThisExtension() throws {
        let path = "/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button"
        let data = try BrowserIntegration.hostManifest(executablePath: path)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(manifest["name"] as? String == BrowserIntegration.hostName)
        #expect(manifest["path"] as? String == path)
        #expect(manifest["type"] as? String == "stdio")
        #expect(BrowserIntegration.storeExtensionIdentifier == "ebolahjpimdoggellhhphincnkkgnfaj")
        #expect(
            BrowserIntegration.allowedOrigins() == [
                "chrome-extension://jbjfjeoghdlmejoehppmpbckijpiheoj/",
                "chrome-extension://ebolahjpimdoggellhhphincnkkgnfaj/",
            ]
        )
        #expect(
            manifest["allowed_origins"] as? [String] == [
                "chrome-extension://jbjfjeoghdlmejoehppmpbckijpiheoj/",
                "chrome-extension://ebolahjpimdoggellhhphincnkkgnfaj/",
            ]
        )

        let storeIdentifier = String(repeating: "a", count: 32)
        #expect(BrowserIntegration.isValidExtensionIdentifier(BrowserIntegration.extensionIdentifier))
        #expect(BrowserIntegration.isValidExtensionIdentifier(storeIdentifier))
        #expect(!BrowserIntegration.isValidExtensionIdentifier("too-short"))
        #expect(!BrowserIntegration.isValidExtensionIdentifier(String(repeating: "z", count: 32)))
        #expect(!BrowserIntegration.isValidExtensionIdentifier(String(repeating: "A", count: 32)))

        #expect(
            BrowserIntegration.allowedExtensionIdentifiers(development: BrowserIntegration.extensionIdentifier, store: storeIdentifier)
                == [BrowserIntegration.extensionIdentifier, storeIdentifier]
        )
        #expect(
            BrowserIntegration.allowedExtensionIdentifiers(
                development: BrowserIntegration.extensionIdentifier, store: BrowserIntegration.extensionIdentifier
            ) == [BrowserIntegration.extensionIdentifier]
        )

        let dualData = try BrowserIntegration.hostManifest(
            executablePath: path,
            extensionIdentifiers: [BrowserIntegration.extensionIdentifier, storeIdentifier]
        )
        let dualManifest = try #require(JSONSerialization.jsonObject(with: dualData) as? [String: Any])
        #expect(dualManifest["allowed_origins"] as? [String] == [
            "chrome-extension://\(BrowserIntegration.extensionIdentifier)/",
            "chrome-extension://\(storeIdentifier)/",
        ])
    }

    @Test func manifestIsWrittenOnlyForBrowsersInUse() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        for profile in ["Google/Chrome", "BraveSoftware/Brave-Browser"] {
            try FileManager.default.createDirectory(
                at: support.appending(path: profile, directoryHint: .isDirectory), withIntermediateDirectories: true
            )
        }

        let installation = try BrowserIntegration.install(
            executablePath: "/tmp/host", supportDirectory: support, browsers: BrowserIntegration.macOSBrowsers
        )

        #expect(installation.browserNames == ["Google Chrome", "Brave"])
        let fileName = "\(BrowserIntegration.hostName).json"
        let expected = [
            "Google/Chrome/NativeMessagingHosts/\(fileName)",
            "BraveSoftware/Brave-Browser/NativeMessagingHosts/\(fileName)",
        ]
        #expect(installation.files.map { $0.path(percentEncoded: false) } == expected.map {
            support.appending(path: $0).path(percentEncoded: false)
        })
        for file in installation.files {
            #expect(try Data(contentsOf: file) == BrowserIntegration.hostManifest(executablePath: "/tmp/host"))
        }
        for absent in ["Chromium", "Microsoft Edge"] {
            #expect(!FileManager.default.fileExists(atPath: support.appending(path: absent).path(percentEncoded: false)))
        }
    }

    @Test func braveAloneIsRegisteredThroughChromesDirectoryToo() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        try FileManager.default.createDirectory(
            at: support.appending(path: "BraveSoftware/Brave-Browser", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        let installation = try BrowserIntegration.install(
            executablePath: "/tmp/host", supportDirectory: support, browsers: BrowserIntegration.macOSBrowsers
        )
        #expect(installation.browserNames == ["Brave"])
        #expect(installation.files.count == 2)
        #expect(installation.files.allSatisfy { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
    }

    @Test func onLinuxEachBrowserInUseIsRegisteredInItsOwnDirectory() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        for profile in ["google-chrome", "chromium", "BraveSoftware/Brave-Browser"] {
            try FileManager.default.createDirectory(
                at: support.appending(path: profile, directoryHint: .isDirectory), withIntermediateDirectories: true
            )
        }
        let installation = try BrowserIntegration.install(
            executablePath: "/usr/local/bin/like-button-host", supportDirectory: support, browsers: BrowserIntegration.linuxBrowsers
        )
        #expect(installation.browserNames == ["Google Chrome", "Brave", "Chromium"])
        let fileName = "\(BrowserIntegration.hostName).json"
        let expected = [
            "google-chrome/NativeMessagingHosts/\(fileName)",
            "BraveSoftware/Brave-Browser/NativeMessagingHosts/\(fileName)",
            "chromium/NativeMessagingHosts/\(fileName)",
        ]
        #expect(installation.files.map { $0.path(percentEncoded: false) } == expected.map {
            support.appending(path: $0).path(percentEncoded: false)
        })
        #expect(!FileManager.default.fileExists(atPath: support.appending(path: "microsoft-edge").path(percentEncoded: false)))
    }

    @Test func thePlatformsOwnBrowsersAndSupportDirectoryAreTheDefault() {
        #if canImport(Darwin)
        #expect(BrowserIntegration.browsers == BrowserIntegration.macOSBrowsers)
        #expect(BrowserIntegration.supportDirectory() == URL.applicationSupportDirectory)
        #elseif os(Windows)
        #expect(BrowserIntegration.browsers == BrowserIntegration.windowsBrowsers)
        // The account's local application data, which the environment names.
        let named = BrowserIntegration.supportDirectory(environment: ["LOCALAPPDATA": #"C:\Users\ada\AppData\Local"#])
        #expect(named.nativePath.hasPrefix(#"C:\Users\ada\AppData\Local"#))
        #else
        #expect(BrowserIntegration.browsers == BrowserIntegration.linuxBrowsers)
        #expect(BrowserIntegration.supportDirectory(environment: ["XDG_CONFIG_HOME": "/configuration"]).path(percentEncoded: false) == "/configuration/")
        // A browser looks under the home folder the environment names, so the host is registered there.
        #expect(BrowserIntegration.supportDirectory(environment: ["HOME": "/home/ada"]).path(percentEncoded: false) == "/home/ada/.config/")
        #endif
    }

    @Test func aBrowserThatLooksInTheRegistryIsGivenOneManifestAndAKeyThatSaysWhereItIs() throws {
        // Windows' browsers, registered with a registry that only takes notes, so the
        // test runs on every platform and writes to no real one.
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        for profile in ["Google/Chrome/User Data", "BraveSoftware/Brave-Browser/User Data", "Microsoft/Edge/User Data"] {
            try FileManager.default.createDirectory(
                at: support.appending(path: profile, directoryHint: .isDirectory), withIntermediateDirectories: true
            )
        }
        var registry: [String: String] = [:]
        let installation = try BrowserIntegration.install(
            executablePath: #"C:\Programs\like-button-host.exe"#, supportDirectory: support,
            browsers: BrowserIntegration.windowsBrowsers, setRegistryValue: { value, key in registry[key] = value }
        )

        #expect(installation.browserNames == ["Google Chrome", "Brave", "Microsoft Edge"])
        // One manifest, in the application's own directory, whichever browsers read it.
        let file = support.appending(path: "\(StoreLocation.reverseDomainName)/\(BrowserIntegration.hostName).json")
        #expect(installation.files == [file])
        let manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(manifest["path"] as? String == #"C:\Programs\like-button-host.exe"#)
        // Each browser's key, once, with the manifest's path as its value; Chromium is not in use.
        let host = BrowserIntegration.hostName
        #expect(installation.registryKeys == [
            #"Software\Google\Chrome\NativeMessagingHosts\"# + host,
            #"Software\BraveSoftware\Brave-Browser\NativeMessagingHosts\"# + host,
            #"Software\Microsoft\Edge\NativeMessagingHosts\"# + host,
        ])
        #expect(Set(registry.keys) == Set(installation.registryKeys))
        #expect(registry.values.allSatisfy { $0 == file.nativePath })

        // Registry-backed status verification reads each registry key instead of trusting disk files alone.
        #expect(
            BrowserIntegration.registrationStatus(
                executablePath: #"C:\Programs\like-button-host.exe"#, supportDirectory: support,
                browsers: BrowserIntegration.windowsBrowsers, readRegistryValue: { registry[$0] }
            ) == .registered(["Google Chrome", "Brave", "Microsoft Edge"])
        )
        // Missing one browser's registry key marks only that browser unregistered.
        registry.removeValue(forKey: #"Software\Microsoft\Edge\NativeMessagingHosts\"# + host)
        #expect(
            BrowserIntegration.registrationStatus(
                executablePath: #"C:\Programs\like-button-host.exe"#, supportDirectory: support,
                browsers: BrowserIntegration.windowsBrowsers, readRegistryValue: { registry[$0] }
            ) == .partiallyRegistered(registered: ["Google Chrome", "Brave"], unregistered: ["Microsoft Edge"])
        )
    }

    @Test func nothingIsWrittenWhenNoBrowserIsInUse() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let installation = try BrowserIntegration.install(executablePath: "/tmp/host", supportDirectory: support)
        #expect(installation == BrowserIntegration.Installation())
        #expect(try FileManager.default.contentsOfDirectory(atPath: support.path(percentEncoded: false)).isEmpty)
    }

    @Test func reinstallingReplacesAStaleExecutablePath() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        try FileManager.default.createDirectory(
            at: support.appending(path: "Chromium", directoryHint: .isDirectory), withIntermediateDirectories: true
        )
        _ = try BrowserIntegration.install(executablePath: "/old/host", supportDirectory: support, browsers: BrowserIntegration.macOSBrowsers)
        let installation = try BrowserIntegration.install(
            executablePath: "/new/host", supportDirectory: support, browsers: BrowserIntegration.macOSBrowsers
        )
        let file = try #require(installation.files.first)
        let manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(manifest["path"] as? String == "/new/host")
    }

    @Test func registrationStatusDistinguishesEmptyUnregisteredRegisteredPartialAndElsewhere() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }

        #expect(
            BrowserIntegration.registrationStatus(
                executablePath: "/Applications/ULB.app/Contents/MacOS/ULB",
                supportDirectory: support,
                browsers: BrowserIntegration.macOSBrowsers
            ) == .noBrowserFound
        )

        try FileManager.default.createDirectory(
            at: support.appending(path: "Google/Chrome", directoryHint: .isDirectory), withIntermediateDirectories: true
        )
        #expect(
            BrowserIntegration.registrationStatus(
                executablePath: "/Applications/ULB.app/Contents/MacOS/ULB",
                supportDirectory: support,
                browsers: BrowserIntegration.macOSBrowsers
            ) == .notRegistered(["Google Chrome"])
        )

        _ = try BrowserIntegration.install(
            executablePath: "/Applications/ULB.app/Contents/MacOS/ULB",
            supportDirectory: support,
            browsers: BrowserIntegration.macOSBrowsers
        )
        #expect(
            BrowserIntegration.registrationStatus(
                executablePath: "/Applications/ULB.app/Contents/MacOS/../MacOS/ULB",
                supportDirectory: support,
                browsers: BrowserIntegration.macOSBrowsers
            ) == .registered(["Google Chrome"])
        )

        try FileManager.default.createDirectory(
            at: support.appending(path: "Chromium", directoryHint: .isDirectory), withIntermediateDirectories: true
        )
        #expect(
            BrowserIntegration.registrationStatus(
                executablePath: "/Applications/ULB.app/Contents/MacOS/ULB",
                supportDirectory: support,
                browsers: BrowserIntegration.macOSBrowsers
            ) == .partiallyRegistered(registered: ["Google Chrome"], unregistered: ["Chromium"])
        )

        #expect(
            BrowserIntegration.registrationStatus(
                executablePath: "/Users/ada/Downloads/ULB.app/Contents/MacOS/ULB",
                supportDirectory: support,
                browsers: BrowserIntegration.macOSBrowsers,
                fileExists: { $0 == "/Applications/ULB.app/Contents/MacOS/ULB" }
            ) == .registeredElsewhere(
                browsers: ["Google Chrome"],
                paths: ["/Applications/ULB.app/Contents/MacOS/ULB"],
                allMissingOnDisk: false
            )
        )
    }

    @Test func refreshStaleRegistrationUpdatesMovedBinaryWithoutTouchingUnregisteredOrLiveCopies() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        try FileManager.default.createDirectory(
            at: support.appending(path: "Chromium", directoryHint: .isDirectory), withIntermediateDirectories: true
        )

        // Never registered: stays unregistered.
        let unregisteredRefresh = try BrowserIntegration.refreshStaleRegistration(
            executablePath: "/Applications/ULB.app/Contents/MacOS/ULB",
            supportDirectory: support,
            browsers: BrowserIntegration.macOSBrowsers
        )
        #expect(unregisteredRefresh == nil)

        // Registered to an older binary that still exists on disk: do not hijack it.
        _ = try BrowserIntegration.install(
            executablePath: "/old/host",
            supportDirectory: support,
            browsers: BrowserIntegration.macOSBrowsers
        )
        let liveCopyRefresh = try BrowserIntegration.refreshStaleRegistration(
            executablePath: "/new/host",
            supportDirectory: support,
            browsers: BrowserIntegration.macOSBrowsers,
            fileExists: { $0 == "/old/host" }
        )
        #expect(liveCopyRefresh == nil)

        // Old binary was moved/removed on disk: refresh automatically to the new location.
        let movedRefresh = try BrowserIntegration.refreshStaleRegistration(
            executablePath: "/new/host",
            supportDirectory: support,
            browsers: BrowserIntegration.macOSBrowsers,
            fileExists: { _ in false }
        )
        #expect(movedRefresh?.browserNames == ["Chromium"])
        #expect(
            BrowserIntegration.registrationStatus(
                executablePath: "/new/host",
                supportDirectory: support,
                browsers: BrowserIntegration.macOSBrowsers
            ) == .registered(["Chromium"])
        )
    }

    @Test func switchingCopiesOnlyChangesReviewedPathsAndLeavesNewBrowsersUnregistered() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let browsers = BrowserIntegration.macOSBrowsers
        for name in ["Chromium", "Microsoft Edge", "Vivaldi"] {
            try FileManager.default.createDirectory(at: support.appending(path: name), withIntermediateDirectories: true)
        }
        func status() -> BrowserIntegration.RegistrationStatus {
            BrowserIntegration.registrationStatus(
                executablePath: "/this/app", supportDirectory: support, browsers: browsers, fileExists: { _ in true }
            )
        }
        _ = try BrowserIntegration.install(
            executablePath: "/other/app", supportDirectory: support, browsers: browsers.filter { $0.name == "Chromium" }
        )
        _ = try BrowserIntegration.install(
            executablePath: "/third/app", supportDirectory: support, browsers: browsers.filter { $0.name == "Vivaldi" }
        )
        let changed = try BrowserIntegration.refreshStaleRegistration(
            executablePath: "/this/app", switchingFrom: ["/other/app"], supportDirectory: support,
            browsers: browsers, fileExists: { _ in true }
        )
        #expect(changed?.browserNames == ["Chromium"])
        #expect(status() == .registeredElsewhere(browsers: ["Vivaldi"], paths: ["/third/app"], allMissingOnDisk: false))
        // Register fills in Edge without rewriting Chromium or claiming Vivaldi.
        let added = try BrowserIntegration.install(
            executablePath: "/this/app", preservingExistingManifests: true, supportDirectory: support, browsers: browsers
        )
        #expect(added.files.count == 1)
        #expect(added.files.first?.path.contains("Microsoft Edge") == true)
        let removed = try BrowserIntegration.uninstall(
            matchingExecutablePath: "/this/app", supportDirectory: support, browsers: browsers
        )
        #expect(removed.browserNames == ["Chromium", "Microsoft Edge"])
        #expect(status() == .registeredElsewhere(browsers: ["Vivaldi"], paths: ["/third/app"], allMissingOnDisk: false))
        _ = try BrowserIntegration.refreshStaleRegistration(
            executablePath: "/this/app", switchingFrom: ["/third/app"], supportDirectory: support,
            browsers: browsers, fileExists: { _ in true }
        )
        #expect(status() == .partiallyRegistered(registered: ["Vivaldi"], unregistered: ["Chromium", "Microsoft Edge"]))
    }

    @Test func outdatedOriginsAreDetectedAndRefreshedWhenNewExtensionIdentifierIsAdded() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        try FileManager.default.createDirectory(
            at: support.appending(path: "Chromium", directoryHint: .isDirectory), withIntermediateDirectories: true
        )

        let devID = BrowserIntegration.extensionIdentifier
        let storeID = String(repeating: "b", count: 32)
        _ = try BrowserIntegration.install(
            executablePath: "/Applications/ULB",
            supportDirectory: support,
            browsers: BrowserIntegration.macOSBrowsers,
            extensionIdentifiers: [devID]
        )

        #expect(
            BrowserIntegration.registrationStatus(
                executablePath: "/Applications/ULB",
                supportDirectory: support,
                browsers: BrowserIntegration.macOSBrowsers,
                extensionIdentifiers: [devID, storeID]
            ) == .outdatedOrigins(["Chromium"])
        )

        let upgraded = try BrowserIntegration.refreshStaleRegistration(
            executablePath: "/Applications/ULB",
            supportDirectory: support,
            browsers: BrowserIntegration.macOSBrowsers,
            extensionIdentifiers: [devID, storeID]
        )
        #expect(upgraded?.browserNames == ["Chromium"])
        #expect(
            BrowserIntegration.registrationStatus(
                executablePath: "/Applications/ULB",
                supportDirectory: support,
                browsers: BrowserIntegration.macOSBrowsers,
                extensionIdentifiers: [devID, storeID]
            ) == .registered(["Chromium"])
        )
    }

    @Test func refreshRemovesExtraOriginsFromExistingTargetsOnly() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        for profile in ["Google/Chrome", "Chromium"] {
            try FileManager.default.createDirectory(
                at: support.appending(path: profile, directoryHint: .isDirectory), withIntermediateDirectories: true
            )
        }
        let browsers = BrowserIntegration.macOSBrowsers.filter { ["Google Chrome", "Chromium"].contains($0.name) }
        let chrome = try #require(browsers.first { $0.name == "Google Chrome" })
        let expected = ["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]
        let installed = try BrowserIntegration.install(
            executablePath: "/same/host", supportDirectory: support, browsers: [chrome],
            extensionIdentifiers: expected + ["bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"]
        )

        let status = BrowserIntegration.registrationStatus(
            executablePath: "/same/host", supportDirectory: support, browsers: browsers, extensionIdentifiers: expected
        )
        #expect(status == .outdatedOrigins(["Google Chrome"]))
        let refreshed = try BrowserIntegration.refreshStaleRegistration(
            executablePath: "/same/host", supportDirectory: support, browsers: browsers, extensionIdentifiers: expected
        )
        #expect(refreshed?.browserNames == ["Google Chrome"])
        #expect(refreshed?.files == installed.files)
        #expect(BrowserIntegration.registrationStatus(
            executablePath: "/same/host", supportDirectory: support, browsers: browsers, extensionIdentifiers: expected
        ) == .partiallyRegistered(registered: ["Google Chrome"], unregistered: ["Chromium"]))
    }

    @Test func registryRefreshRepairsTheObservedManifestAndPreservesAnotherInstallation() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let browsers = BrowserIntegration.windowsBrowsers.filter { ["Google Chrome", "Microsoft Edge", "Chromium"].contains($0.name) }
        for browser in browsers {
            try FileManager.default.createDirectory(
                at: support.appending(path: browser.profileDirectory, directoryHint: .isDirectory), withIntermediateDirectories: true
            )
        }
        let chrome = try #require(browsers.first { $0.name == "Google Chrome" })
        let edge = try #require(browsers.first { $0.name == "Microsoft Edge" })
        var registry: [String: String] = [:]
        let existingHost = support.appending(path: "Other Host")
        let newHost = support.appending(path: "New Host")
        let retiredHost = support.appending(path: "Retired Host")
        try Data().write(to: existingHost)
        let live = try BrowserIntegration.install(
            executablePath: existingHost.nativePath, supportDirectory: support, browsers: [edge],
            setRegistryValue: { registry[$1] = $0 }
        )
        let liveFile = try #require(live.files.first)
        let original = try Data(contentsOf: liveFile)
        let staleFile = support.appending(path: "Previous Host.json")
        var staleManifest = try #require(JSONSerialization.jsonObject(
            with: BrowserIntegration.hostManifest(executablePath: retiredHost.nativePath)
        ) as? [String: Any])
        staleManifest["name"] = "old-host"
        staleManifest["type"] = "old-type"
        try JSONSerialization.data(withJSONObject: staleManifest).write(to: staleFile)
        let chromeKey = try #require(chrome.registryKeys.first)
        registry["\(chromeKey)\\\(BrowserIntegration.hostName)"] = staleFile.nativePath

        let refreshed = try BrowserIntegration.refreshStaleRegistration(
            executablePath: newHost.nativePath, supportDirectory: support, browsers: browsers,
            readRegistryValue: { registry[$0] }
        )
        #expect(refreshed?.browserNames == ["Google Chrome"])
        #expect(refreshed?.files == [staleFile])
        #expect(try Data(contentsOf: liveFile) == original)
        #expect(try Data(contentsOf: staleFile) == BrowserIntegration.hostManifest(executablePath: newHost.nativePath))
        #expect(registry.count == 2)
    }

    @Test func announcementSurvivesItsUserInfoForm() {
        let announcement = NativeMessagingHost.Announcement(reactionIdentifier: "heart", storePath: "/tmp/store/")
        #expect(NativeMessagingHost.Announcement(userInfo: announcement.userInfo) == announcement)
        #expect(NativeMessagingHost.Announcement(userInfo: nil) == nil)
        #expect(NativeMessagingHost.Announcement(userInfo: ["reaction": "heart"]) == nil)
        #expect(NativeMessagingHost.storePath(of: URL(fileURLWithPath: "/tmp/a/../store", isDirectory: true)) == "/tmp/store/")
    }

    @Test func arcVivaldiAndOperaAreRegisteredOnMacOS() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        for profile in ["Arc/User Data", "Vivaldi", "com.operasoftware.Opera"] {
            try FileManager.default.createDirectory(
                at: support.appending(path: profile, directoryHint: .isDirectory), withIntermediateDirectories: true
            )
        }
        let installation = try BrowserIntegration.install(
            executablePath: "/tmp/host", supportDirectory: support, browsers: BrowserIntegration.macOSBrowsers
        )
        #expect(installation.browserNames == ["Arc", "Vivaldi", "Opera"])
        let fileName = "\(BrowserIntegration.hostName).json"
        #expect(installation.files.map { $0.path(percentEncoded: false) } == [
            support.appending(path: "Arc/User Data/NativeMessagingHosts/\(fileName)").path(percentEncoded: false),
            support.appending(path: "Vivaldi/NativeMessagingHosts/\(fileName)").path(percentEncoded: false),
            support.appending(path: "com.operasoftware.Opera/NativeMessagingHosts/\(fileName)").path(percentEncoded: false),
        ])
    }

    @Test func uninstallRemovesManifestsAndRegistryKeysCleanly() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        for profile in ["Google/Chrome", "BraveSoftware/Brave-Browser"] {
            try FileManager.default.createDirectory(
                at: support.appending(path: profile, directoryHint: .isDirectory), withIntermediateDirectories: true
            )
        }
        let installed = try BrowserIntegration.install(
            executablePath: "/tmp/host", supportDirectory: support, browsers: BrowserIntegration.macOSBrowsers
        )
        #expect(installed.files.count == 2)

        let removed = try BrowserIntegration.uninstall(
            supportDirectory: support, browsers: BrowserIntegration.macOSBrowsers
        )
        #expect(removed.browserNames == ["Google Chrome", "Brave"])
        #expect(removed.files == installed.files)
        #expect(
            BrowserIntegration.registrationStatus(
                executablePath: "/tmp/host", supportDirectory: support, browsers: BrowserIntegration.macOSBrowsers
            ) == .notRegistered(["Google Chrome", "Brave"])
        )
        // Idempotent when already uninstalled.
        let again = try BrowserIntegration.uninstall(
            supportDirectory: support, browsers: BrowserIntegration.macOSBrowsers
        )
        #expect(again == BrowserIntegration.Installation())

        // Windows registry-backed uninstallation removes keys and the shared manifest file.
        let winSupport = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: winSupport) }
        try FileManager.default.createDirectory(
            at: winSupport.appending(path: "BraveSoftware/Brave-Browser/User Data", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        var registry: [String: String] = [:]
        let winInstalled = try BrowserIntegration.install(
            executablePath: #"C:\Programs\like-button-host.exe"#,
            supportDirectory: winSupport,
            browsers: BrowserIntegration.windowsBrowsers,
            setRegistryValue: { value, key in registry[key] = value }
        )
        #expect(winInstalled.registryKeys.count == 2)
        let winRemoved = try BrowserIntegration.uninstall(
            supportDirectory: winSupport,
            browsers: BrowserIntegration.windowsBrowsers,
            deleteRegistryKey: { registry.removeValue(forKey: $0) != nil }
        )
        #expect(winRemoved.browserNames == ["Brave"])
        #expect(winRemoved.registryKeys == winInstalled.registryKeys)
        #expect(winRemoved.files == winInstalled.files)
        #expect(registry.isEmpty)
        for file in winInstalled.files {
            #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        }
    }
}
