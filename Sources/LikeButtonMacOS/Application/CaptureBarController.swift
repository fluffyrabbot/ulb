// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost
import Observation

extension CaptureBarConfiguration.SiteScope {
    var title: String {
        switch self {
        case .allSites: "All Sites"
        case .integratedSitesOnly: "Supported Sites Only"
        case .disabled: "Off"
        }
    }
}

extension CaptureBarConfiguration.Availability {
    var title: String {
        switch self {
        case .everywhere: "Everything"
        case .contentOnly: "Content Only"
        case .mediaAndSelections: "Media, Links & Selection"
        case .custom: "Custom"
        }
    }
}

extension CaptureBarConfiguration.TargetFamily {
    var title: String {
        switch self {
        case .media: "Images, Video & Graphics"
        case .selection: "Selected Text"
        case .postsAndCards: "Posts & Article Cards"
        case .links: "Links & Documents"
        case .blocks: "Code Blocks, Quotes & Embeds"
        case .page: "Bare Page Background"
        }
    }
}

extension CaptureBarConfiguration.ModifierBehavior {
    var title: String {
        switch self {
        case .suppressWithOption: "Option Hides Bar"
        case .requireOption: "Require Option"
        case .always: "Always Open"
        }
    }
}

/// Manages the unified browser pointer capture bar configuration stored in `HostSettingsStore`.
@MainActor
@Observable
final class CaptureBarController {
    private let setting: ObservableSetting<CaptureBarConfiguration>

    var configuration: CaptureBarConfiguration {
        get { setting.value }
        set { setting.value = newValue }
    }

    var siteScope: CaptureBarConfiguration.SiteScope {
        get { configuration.siteScope }
        set {
            var updated = configuration
            updated.siteScope = newValue
            configuration = updated
        }
    }

    var availability: CaptureBarConfiguration.Availability {
        get { configuration.availability }
        set {
            var updated = configuration
            updated.setAvailability(newValue)
            configuration = updated
        }
    }

    var orientation: Orientation {
        get { configuration.orientation }
        set {
            var updated = configuration
            updated.orientation = newValue
            configuration = updated
        }
    }

    var modifierBehavior: CaptureBarConfiguration.ModifierBehavior {
        get { configuration.modifierBehavior }
        set {
            var updated = configuration
            updated.modifierBehavior = newValue
            configuration = updated
        }
    }

    var hostRules: [String: CaptureBarConfiguration.HostPolicy] {
        configuration.hostRules
    }

    var summary: String {
        guard siteScope != .disabled else { return "Off" }
        var parts = [availability.title, orientation.title, modifierBehavior.title]
        if !hostRules.isEmpty {
            let count = hostRules.count
            parts.append(count == 1 ? "1 site rule" : "\(count) site rules")
        }
        return parts.joined(separator: " · ")
    }

    init(settings: HostSettingsStore) {
        self.setting = .hostSetting(settings, keyPath: \.captureBar)
    }

    func isTargetEnabled(_ target: CaptureBarConfiguration.TargetFamily) -> Bool {
        configuration.isTargetEnabled(target)
    }

    func setTarget(_ target: CaptureBarConfiguration.TargetFamily, enabled: Bool) {
        var updated = configuration
        updated.setTarget(target, enabled: enabled)
        configuration = updated
    }

    @discardableResult
    func setHostPolicy(_ policy: CaptureBarConfiguration.HostPolicy?, for host: String) -> Bool {
        var updated = configuration
        let accepted = updated.setHostPolicy(policy, for: host)
        if accepted {
            configuration = updated
        }
        return accepted
    }

    func applyProfileDefaults(from profileConfiguration: CaptureBarConfiguration) {
        var updated = configuration
        updated.applyProfileDefaults(from: profileConfiguration)
        configuration = updated
    }

    func settingDidChangeElsewhere() {
        setting.refresh()
    }
}
