// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost
import Observation

extension CaptureBarConfiguration.SiteScope {
    var title: String {
        switch self {
        case .allSites: String(localized: "All Sites", bundle: .module)
        case .integratedSitesOnly: String(localized: "Supported Sites Only", bundle: .module)
        case .disabled: String(localized: "Off", bundle: .module, comment: "The bar on pages is never shown")
        }
    }
}

extension CaptureBarConfiguration.Availability {
    var title: String {
        switch self {
        case .everywhere: String(localized: "Everything", bundle: .module)
        case .contentOnly: String(localized: "Content Only", bundle: .module)
        case .mediaAndSelections: String(localized: "Media, Links & Selection", bundle: .module)
        case .custom: String(localized: "Custom", bundle: .module)
        }
    }
}

extension CaptureBarConfiguration.TargetFamily {
    var title: String {
        switch self {
        case .media: String(localized: "Images, Video & Graphics", bundle: .module)
        case .selection: String(localized: "Selected Text", bundle: .module)
        case .postsAndCards: String(localized: "Posts & Article Cards", bundle: .module)
        case .links: String(localized: "Links & Documents", bundle: .module)
        case .blocks: String(localized: "Code Blocks, Quotes & Embeds", bundle: .module)
        case .page: String(localized: "Bare Page Background", bundle: .module)
        }
    }
}

extension CaptureBarConfiguration.ModifierBehavior {
    var title: String {
        switch self {
        case .suppressWithOption: String(localized: "Option Hides Bar", bundle: .module)
        case .requireOption: String(localized: "Require Option", bundle: .module)
        case .always: String(localized: "Always Open", bundle: .module)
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

    func settingDidChangeElsewhere() {
        setting.refresh()
    }
}
