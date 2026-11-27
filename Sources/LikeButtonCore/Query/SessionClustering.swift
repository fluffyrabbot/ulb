// SPDX-License-Identifier: MIT

import Foundation

/// Groups items into contiguous saving sittings across reactions and normalizes
/// source-application labels across all consumers (macOS History and MCP server).
public enum SessionClustering: Sendable {
    /// The longest pause between one save and the next within a session (30 minutes).
    public static let sessionPause: TimeInterval = 30 * 60

    /// Computes the saving session interval for each item in `items`.
    public static func sessions(of items: [Item]) -> [Item.ID: DateInterval] {
        let isDescending = zip(items, items.dropFirst()).allSatisfy { $0.captureDate >= $1.captureDate }
        return sessions(ofSortedNewestFirst: isDescending ? items : items.sorted(by: { $0.captureDate > $1.captureDate }))
    }

    /// Computes the saving session interval for each item when `items` is already sorted newest first.
    public static func sessions(ofSortedNewestFirst items: [Item]) -> [Item.ID: DateInterval] {
        var sessions: [Item.ID: DateInterval] = [:]
        var sitting: [Item] = []
        func close() {
            guard let newest = sitting.first, let oldest = sitting.last else { return }
            let session = DateInterval(start: oldest.captureDate, end: newest.captureDate)
            for item in sitting { sessions[item.id] = session }
            sitting = []
        }
        for item in items {
            if item.provenance.method == .archiveImport {
                close()
                sessions[item.id] = DateInterval(start: item.captureDate, duration: 0)
                continue
            }
            if let previous = sitting.last, previous.captureDate.timeIntervalSince(item.captureDate) > sessionPause {
                close()
            }
            sitting.append(item)
        }
        close()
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
