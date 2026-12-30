// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Observation
import PermissionGuide
import ServiceManagement
import SwiftUI

/// How the application stands as a login item with macOS.
enum LoginItemStatus: Equatable, Sendable {
    case enabled
    case notRegistered
    case requiresApproval
    case notFound
}

/// Abstracts `SMAppService.mainApp` so the controller can be tested without touching
/// the host's login items.
protocol LoginItemService: Sendable {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
}

struct SystemLoginItemService: LoginItemService {
    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .notRegistered: .notRegistered
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    func register() throws {
        try SMAppService.mainApp.register()
    }

    func unregister() throws {
        try SMAppService.mainApp.unregister()
    }
}

/// Manages the Start at Login setting and any approval or registration error macOS reports.
///
/// A login item whose switch is off under App Background Activity in System Settings
/// stands as `requiresApproval`; the guide leads there, as soon as Start at Login is turned
/// on in that state and again from the button beside the setting.
@MainActor
@Observable
final class LoginItemController {
    private let service: any LoginItemService
    @ObservationIgnored private let guide: any SettingsGuide

    private(set) var status: LoginItemStatus
    private(set) var errorMessage: String?

    /// - Parameter guide: leads to App Background Activity; nil for `PermissionGuide`.
    init(service: any LoginItemService = SystemLoginItemService(), guide: (any SettingsGuide)? = nil) {
        self.service = service
        self.guide = guide ?? PermissionGuide(list: .appBackgroundActivity()) { service.status == .enabled }
        self.status = service.status
    }

    var isEnabled: Bool {
        get { status == .enabled || status == .requiresApproval }
        set { setEnabled(newValue) }
    }

    var statusNote: String? {
        if let errorMessage { return errorMessage }
        if status == .requiresApproval {
            return guide.instruction
        }
        return nil
    }

    var needsSystemSettingsApproval: Bool {
        status == .requiresApproval && errorMessage == nil
    }

    func refresh() {
        status = service.status
        errorMessage = nil
    }

    func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        status = service.status
        if enabled, needsSystemSettingsApproval { openSystemSettings() }
    }

    /// Opens System Settings at App Background Activity, with the guide beside it.
    func openSystemSettings() {
        guide.show { [weak self] in self?.refresh() }
    }
}


/// The same optional login setting and approval path in General and Getting Started.
struct LoginItemControls: View {
    @Bindable var loginItem: LoginItemController

    var body: some View {
        Toggle(String(localized: "Open Universal Like Button when you sign in", bundle: .module), isOn: $loginItem.isEnabled)
        if let note = loginItem.statusNote {
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if loginItem.needsSystemSettingsApproval {
            Button(String(localized: "Open System Settings", bundle: .module)) { loginItem.openSystemSettings() }
        }
    }
}
