import AppKit
import Testing
@testable import LikeButtonMacOS

@MainActor
@Suite struct AboutPanelTests {
    @Test func optionsCarryApplicationNameVersionBuildAndTablerAttribution() throws {
        let options = AboutPanel.options()
        #expect(options[.applicationName] as? String == "Universal Like Button")

        let shortVersion = try #require(options[.applicationVersion] as? String)
        let buildVersion = try #require(options[.version] as? String)
        #expect(!shortVersion.isEmpty)
        #expect(!buildVersion.isEmpty)

        let credits = try #require(options[.credits] as? NSAttributedString)
        #expect(credits.string.contains("Tabler"))
        #expect(credits.string.contains("MIT"))
    }
}
