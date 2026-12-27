// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import LikeButtonCore
import LikeButtonHost
import SwiftUI
import Testing
@testable import LikeButtonMacOS

@Suite @MainActor struct Wave5AccessibilityTests {
    @Test func captureControllerPostsNonVisualAnnouncementsForSuccessDuplicateAndFailure() async throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let controller = CaptureController(store: temporary.store)
        controller.receiptLogProvider = { _ in nil }

        var announcements: [(message: String, priority: NSAccessibilityPriorityLevel)] = []
        controller.announceAccessibility = { message, priority in
            announcements.append((message, priority))
        }

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("Accessible note", forType: .string)

        // 1. First clipboard save announces success with medium priority.
        let first = controller.saveClipboard(pasteboard, under: like)
        #expect(first == .saved)
        await controller.waitForPendingSaves()
        #expect(announcements.contains { $0.message == "Saved 1 item under \(like.title)." && $0.priority == .medium })

        // 2. Duplicate clipboard save announces already-saved with low priority.
        let second = controller.saveClipboard(pasteboard, under: like)
        #expect(second == .alreadySaved)
        #expect(announcements.contains { $0.message == "Already saved under \(like.title)." && $0.priority == .low })

        // 3. Failure while store is marked moving announces failure with high priority.
        let marker = temporary.store.rootDirectory.appending(path: ".moving")
        try Data().write(to: marker)
        defer { try? FileManager.default.removeItem(at: marker) }
        pasteboard.clearContents()
        pasteboard.setString("Will fail while moving", forType: .string)
        _ = controller.saveClipboard(pasteboard, under: like)
        await controller.waitForPendingSaves()
        #expect(announcements.contains { $0.message.contains("could not be saved") && $0.priority == .high })
    }

    @Test func newSettingsAndFilingSurfacesRenderCleanlyUnderNarrowWidthAndRTLLayoutDirection() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        _ = try temporary.store.save(Capture(content: .text("Sample"), title: "Sample"), reaction: like, method: .clipboard)
        try temporary.store.establishIdentity()

        let settings = temporary.settings
        let bindings = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let journal = ReplicaJournalStore(file: temporary.directory.appending(path: "replica-journal.json"))

        func verifyRenders<V: View>(_ view: V, width: CGFloat, height: CGFloat) {
            for direction in [LayoutDirection.leftToRight, LayoutDirection.rightToLeft] {
                let hosting = NSHostingController(
                    rootView: view
                        .environment(\.layoutDirection, direction)
                        .frame(width: width, height: height)
                )
                hosting.view.frame = NSRect(x: 0, y: 0, width: width, height: height)
                hosting.view.layoutSubtreeIfNeeded()
                let fitting = hosting.view.fittingSize
                #expect(fitting.width.isFinite && fitting.height.isFinite)
            }
        }

        verifyRenders(
            StorageCustodyView(
                storeProvider: { temporary.store },
                settings: settings,
                bindingStore: bindings,
                replicaJournal: journal
            ),
            width: 560,
            height: 500
        )
        verifyRenders(
            StoreDoctorSheet(
                storeProvider: { temporary.store },
                settings: settings,
                bindingStore: bindings,
                replicaJournal: journal
            ),
            width: 520,
            height: 460
        )
        verifyRenders(
            LibraryAdoptionSheet(store: temporary.store, bindingStore: bindings, onAdopted: {}),
            width: 520,
            height: 480
        )
        verifyRenders(
            ReplicaSetupSheet(store: temporary.store, bindingStore: bindings, onConfigured: {}),
            width: 500,
            height: 460
        )
    }
}
