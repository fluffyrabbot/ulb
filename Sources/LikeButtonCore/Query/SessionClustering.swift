// SPDX-License-Identifier: MIT

import Foundation

/// Groups items into contiguous saving sittings across reactions and normalizes
/// source-application labels across all consumers (macOS History and MCP server).
public enum SessionClustering: Sendable {
    /// The longest pause between one save and the next within a session (30 minutes).
    public static let sessionPause: TimeInterval = 30 * 60

    /// Computes the saving session interval for each item in `items`.
    public static func sessions(of items: [Item]) -> [Item.ID: DateInterval] {
        let isDescending = items.indices.dropFirst().allSatisfy { items[$0 - 1].captureDate >= items[$0].captureDate }
        return sessions(ofSortedNewestFirst: isDescending ? items : items.sorted(by: { $0.captureDate > $1.captureDate }))
    }

    /// Computes the saving session interval for each item when `items` is already sorted newest first.
    public static func sessions(ofSortedNewestFirst items: [Item]) -> [Item.ID: DateInterval] {
        var sessions: [Item.ID: DateInterval] = [:]
        sessions.reserveCapacity(items.count)
        var start = items.startIndex
        while start < items.endIndex {
            var end = start + 1
            if items[start].provenance.method != .archiveImport {
                while end < items.endIndex, items[end].provenance.method != .archiveImport,
                      items[end - 1].captureDate.timeIntervalSince(items[end].captureDate) <= sessionPause {
                    end += 1
                }
            }
            let session = DateInterval(start: items[end - 1].captureDate, end: items[start].captureDate)
            for index in start..<end { sessions[items[index].id] = session }
            start = end
        }
        return sessions
    }
}

public extension Item {
    /// The application an item came from, falling back to `"Clipboard"` for clipboard saves
    /// or `"Share Sheet"` for share/service saves whose origin application was not recorded.
    var sourceApplicationLabel: String? {
        if let name = provenance.application?.name, !name.isEmpty { return name }
        switch provenance.method {
        case .clipboard: return "Clipboard"
        case .shareSheet: return "Share Sheet"
        default: return nil
        }
    }
}
