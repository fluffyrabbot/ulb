// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonMacOS
import Sparkle

/// Connects `UpdateController` to Sparkle 2 with gentle scheduled reminders for a menu bar app.
@MainActor
final class SparkleUpdateDriver: NSObject, UpdateDriver {
    private var updaterController: SPUStandardUpdaterController?
    private var observations: [NSKeyValueObservation] = []

    var onStateChange: (() -> Void)?
    private(set) var pendingUpdateVersion: String?

    var canCheckForUpdates: Bool {
        updaterController?.updater.canCheckForUpdates ?? false
    }

    var automaticallyChecksForUpdates: Bool {
        get { updaterController?.updater.automaticallyChecksForUpdates ?? false }
        set { updaterController?.updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { updaterController?.updater.automaticallyDownloadsUpdates ?? false }
        set { updaterController?.updater.automaticallyDownloadsUpdates = newValue }
    }

    func start() throws {
        guard updaterController == nil else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: self,
            userDriverDelegate: self
        )
        updaterController = controller
        observations = [
            controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.onStateChange?()
                }
            },
            controller.updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.onStateChange?()
                }
            },
        ]
        try controller.updater.start()
    }

    func checkForUpdates() {
        NSApplication.shared.activateRegardless()
        updaterController?.checkForUpdates(nil)
    }

    private func setPendingUpdateVersion(_ version: String?) {
        guard pendingUpdateVersion != version else { return }
        pendingUpdateVersion = version
        onStateChange?()
    }
}

extension SparkleUpdateDriver: SPUUpdaterDelegate {}

extension SparkleUpdateDriver: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        immediateFocus
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        let version = state.userInitiated ? nil : update.displayVersionString
        Task { @MainActor [weak self] in
            self?.setPendingUpdateVersion(version)
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        Task { @MainActor [weak self] in
            self?.setPendingUpdateVersion(nil)
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        Task { @MainActor [weak self] in
            self?.setPendingUpdateVersion(nil)
        }
    }
}
