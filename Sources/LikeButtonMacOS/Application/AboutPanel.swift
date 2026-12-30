// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Foundation
import LikeButtonHost

/// Use the process bundle even when another copy is installed in Applications.
struct RunningApplication {
    let url: URL
    let versionAndBuild: String

    init(bundle: Bundle = .main) {
        url = bundle.bundleURL
        versionAndBuild = "\(AboutPanel.versionString(bundle: bundle)) (\(AboutPanel.buildString(bundle: bundle)))"
    }
}

/// Builds and presents the standard About panel from the application bundle's metadata.
enum AboutPanel {
    static func versionString(bundle: Bundle = .main) -> String {
        let value = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? BuildVersion.fallback : trimmed
    }

    static func buildString(bundle: Bundle = .main) -> String {
        let value = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "1" : trimmed
    }

    static func credits() -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return NSAttributedString(
            string: String(localized: """
            A floating reaction button and local archive in ordinary files.
            Icons from Tabler Icons and animals from Fluent UI Emoji (MIT license).
            Updates via Sparkle (MIT and 2-clause BSD licenses).
            """, bundle: .module),
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: style,
            ]
        )
    }

    static func options(bundle: Bundle = .main) -> [NSApplication.AboutPanelOptionKey: Any] {
        let rawCopyright = bundle.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? ""
        let copyright = rawCopyright.trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            .applicationName: "Universal Like Button",
            .applicationVersion: versionString(bundle: bundle),
            .version: buildString(bundle: bundle),
            .credits: credits(),
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): copyright,
        ]
    }

    @MainActor
    static func show(bundle: Bundle = .main) {
        NSApplication.shared.activateRegardless()
        NSApplication.shared.orderFrontStandardAboutPanel(options: options(bundle: bundle))
    }
}
