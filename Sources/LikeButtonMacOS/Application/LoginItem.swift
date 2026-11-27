// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Observation
import ServiceManagement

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
    @MainActor func openSystemSettings()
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

    @MainActor func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// Manages the Start at Login setting and any approval or registration error macOS reports.
@MainActor
@Observable
final class LoginItemController {
    private let service: any LoginItemService

    private(set) var status: LoginItemStatus
    private(set) var errorMessage: String?

    init(service: any LoginItemService = SystemLoginItemService()) {
        self.service = service
        self.status = service.status
    }

    var isEnabled: Bool {
        get { status == .enabled || status == .requiresApproval }
        set { setEnabled(newValue) }
    }

    var statusNote: String? {
        if let errorMessage { return errorMessage }
        if status == .requiresApproval {
            return "Allow Universal Like Button under Login Items in System Settings."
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
    }

    func openSystemSettings() {
        service.openSystemSettings()
    }
}
