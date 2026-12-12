import AppKit
import Testing
@testable import LikeButtonMacOS

@MainActor
@Suite struct AboutPanelTests {
    @Test func generalIdentifiesTheProcessBundleEvenOutsideApplications() throws {
        let temporary = try TemporaryStore()
        let url = temporary.directory.appending(path: "Development Copy.app", directoryHint: .isDirectory)
        let contents = url.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "local.fixture.\(UUID().uuidString)",
                    "CFBundleShortVersionString": "0.5.1", "CFBundleVersion": "6"]
        try PropertyListEncoder().encode(info).write(to: contents.appending(path: "Info.plist"))
        let bundle = try #require(Bundle(url: url))
        let app = RunningApplication(bundle: bundle)
        #expect(app.url == url)
        #expect(app.versionAndBuild == "0.5.1 (6)")
        #expect(RunningApplication().url == Bundle.main.bundleURL)
    }

    @Test func optionsCarryApplicationNameVersionBuildAndThirdPartyAttribution() throws {
        let options = AboutPanel.options()
        #expect(options[.applicationName] as? String == "Universal Like Button")

        let shortVersion = try #require(options[.applicationVersion] as? String)
        let buildVersion = try #require(options[.version] as? String)
        #expect(!shortVersion.isEmpty)
        #expect(!buildVersion.isEmpty)

        let credits = try #require(options[.credits] as? NSAttributedString)
        #expect(credits == AboutPanel.credits())
        #expect(credits.string.contains("Tabler Icons"))
        #expect(credits.string.contains("Fluent UI Emoji"))
        #expect(credits.string.contains("Sparkle"))
        #expect(credits.string.contains("MIT"))
        #expect(credits.string.contains("2-clause BSD"))
    }
}
