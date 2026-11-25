import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct ArchiveSettingsControllerTests {
    @Test func everyNewEntryIsImportedAndASecondImportFindsThemSaved() throws {
        let temporary = try TemporaryStore()

        var lines: [String] = ["<!DOCTYPE NETSCAPE-Bookmark-file-1><DL><p>"]
        for index in 0..<60 {
            lines.append(#"<DT><A HREF="https://example.com/p/\#(index)" ADD_DATE="1800000000">Bookmark \#(index)</A>"#)
        }
        lines.append("</DL><p>")
        let htmlFile = temporary.directory.appending(path: "bookmarks.html")
        try Data(lines.joined(separator: "\n").utf8).write(to: htmlFile)

        var events: [String] = []
        let controller = ArchiveSettingsController(
            store: temporary.store,
            onPauseWatcher: { events.append("pause") },
            onResumeWatcher: { flush in events.append("resume:\(flush)") },
            onDidImport: { events.append("reload") }
        )

        controller.selectFile(htmlFile)
        #expect(controller.previewReport?.importedCount == 60)
        #expect(controller.previewSummary == "Ready to import 60 new items (0 already saved).")

        controller.runImport()
        #expect(controller.lastImportReport?.importedCount == 60)
        #expect(controller.importResultSummary == "Imported 60 of 60 (0 already saved)")
        #expect(events == ["pause", "reload", "resume:false"])
        #expect(try temporary.store.items().count == 60)

        let again = ArchiveSettingsController(store: temporary.store)
        again.selectFile(htmlFile)
        #expect(again.previewReport?.importedCount == 0)
        #expect(again.previewSummary == "All 60 entries are already saved.")
    }

    @Test func anImportThatStopsPartwayPassesOnTheChangesTheWatcherHeldBack() throws {
        let temporary = try TemporaryStore()
        let htmlFile = temporary.directory.appending(path: "bookmarks.html")
        try Data(#"<DL><p><DT><A HREF="https://example.com/one">One</A><DT><A HREF="javascript:void(0)">Bookmarklet</A></DL>"#.utf8).write(to: htmlFile)
        var events: [String] = []
        let controller = ArchiveSettingsController(
            store: temporary.store,
            onPauseWatcher: { events.append("pause") },
            onResumeWatcher: { flush in events.append("resume:\(flush)") },
            onDidImport: { events.append("reload") }
        )
        controller.selectFile(htmlFile)
        #expect(controller.previewSummary == "Ready to import 1 new item (0 already saved). 1 entry was left out: not a web page, or unreadable.")

        try FileManager.default.removeItem(at: htmlFile)
        controller.runImport()
        #expect(events == ["pause", "resume:true"])
        #expect(controller.lastError != nil)
        #expect(controller.isImporting == false)
    }
}
