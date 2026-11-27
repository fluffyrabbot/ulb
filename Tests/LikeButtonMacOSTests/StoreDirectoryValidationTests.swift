// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@Suite struct StoreDirectoryValidationTests {
    @Test func systemFoldersAndLinkedAncestorsAreRejected() throws {
        let temporary = try TemporarySettings()
        let manager = FileManager.default
        let target = temporary.directory.appending(path: "actual/child", directoryHint: .isDirectory)
        try manager.createDirectory(at: target, withIntermediateDirectories: true)
        let link = temporary.directory.appending(path: "alias")
        try manager.createSymbolicLink(at: link, withDestinationURL: target.deletingLastPathComponent())
        for directory in [URL(fileURLWithPath: "/System"), link, link.appending(path: "child")] {
            #expect(StoreLocationChange.of(chosen: directory, current: temporary.directory) == .unsafeDirectory)
        }
    }
}
