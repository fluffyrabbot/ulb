import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct ArchiveSettingsControllerTests {
    @Test func previewsAndImportsWithSampleCapOrUnlockedLimitAndLifecycleCallbacks() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)

        var lines: [String] = ["<!DOCTYPE NETSCAPE-Bookmark-file-1><DL><p>"]
        for index in 0..<60 {
            lines.append(#"<DT><A HREF="https://example.com/p/\#(index)" ADD_DATE="1800000000">Bookmark \#(index)</A>"#)
        }
        lines.append("</DL><p>")
        let htmlFile = temporary.directory.appending(path: "bookmarks.html")
        try Data(lines.joined(separator: "\n").utf8).write(to: htmlFile)

        var events: [String] = []
        let limitedController = ArchiveSettingsController(
            store: temporary.store,
            catalog: catalog,
            isArchiveImportUnlocked: false,
            isOCRAvailable: false,
            onRebuildIndex: { events.append("rebuild") },
            onPauseWatcher: { events.append("pause") },
            onResumeWatcher: { flush in events.append("resume:\(flush)") },
            onDidImport: { events.append("reload") }
        )

        #expect(limitedController.indexStatusSummary == "Available in Pro")
        limitedController.selectFile(htmlFile)
        #expect(limitedController.previewReport?.importedCount == 60)
        #expect(limitedController.previewSummary?.contains("50") == true)

        limitedController.runImport()
        #expect(limitedController.lastImportReport?.importedCount == ArchiveImportCoordinator.freeSampleLimit)
        #expect(limitedController.lastImportReport?.wasCappedByLimit == true)
        #expect(limitedController.importResultSummary?.contains("50 of 60") == true)
        #expect(events == ["pause", "reload", "resume:false"])

        limitedController.rebuildIndex()
        #expect(events.last == "rebuild")

        // Unlocked Pro controller imports remaining 10 items without hitting limit.
        let unlockedController = ArchiveSettingsController(
            store: temporary.store,
            catalog: catalog,
            isArchiveImportUnlocked: true,
            isOCRAvailable: true,
            enrichmentStatus: EnrichmentStatus(isIndexing: false, catalogItemCount: 50, ocrIndexedCount: 12, pendingOCRCount: 0)
        )
        #expect(unlockedController.indexStatusSummary == "Indexed 12 of 50 items")
        unlockedController.selectFile(htmlFile)
        #expect(unlockedController.previewReport?.importedCount == 10)
        #expect(unlockedController.previewReport?.skippedDuplicateCount == 50)
        unlockedController.runImport()
        #expect(unlockedController.lastImportReport?.importedCount == 10)
        #expect(unlockedController.lastImportReport?.wasCappedByLimit == false)
        #expect(try temporary.store.items().count == 60)
    }
}
