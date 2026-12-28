// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Runs `work` synchronously on `@MainActor` when already on the main thread, or hops
/// to `@MainActor` asynchronously from background threads.
func deliverToMainActor(_ work: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated(work)
    } else {
        Task { @MainActor in work() }
    }
}
