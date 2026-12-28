// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost

/// Records privacy-safe local `CaptureReceipt` entries for macOS capture paths
/// (button drops, clipboard saves, and Services/Share saves) without duplicating
/// byte-counting and item-kind classification logic.
enum CaptureReceiptRecorder: Sendable {
    static func recordSaved(
        _ items: [Item],
        reaction: Reaction,
        method: Provenance.Method,
        failedCount: Int = 0,
        in store: ItemStore,
        receiptLogProvider: @Sendable (URL) -> CaptureReceiptLog? = { CaptureReceiptLog.defaultLog(for: $0) }
    ) {
        guard let log = receiptLogProvider(store.rootDirectory), let first = items.first else { return }
        let kind: String = switch first.payload {
        case .image: "image"
        case .file: "file"
        case .link: "link"
        case .text: "text"
        }
        let bytes = items.reduce(Int64(0)) { sum, item in
            let size = (try? FileManager.default.attributesOfItem(
                atPath: store.fileURL(of: item).nativePath
            )[.size] as? NSNumber)?.int64Value ?? 0
            return sum + size
        }
        log.append(
            CaptureReceipt(
                method: method,
                reactionID: reaction.id,
                itemUUIDs: items.compactMap { store.itemUUID(of: $0) },
                itemKind: kind,
                itemCount: items.count,
                byteCount: bytes,
                outcome: failedCount > 0 ? .partialFailure : .saved,
                omittedMediaCount: failedCount
            ),
            storeID: store.identity,
            sessionKey: NativeMessagingHost.storePath(of: store.rootDirectory)
        )
    }

    static func recordFailed(
        reaction: Reaction,
        method: Provenance.Method,
        error: any Error,
        in store: ItemStore,
        receiptLogProvider: @Sendable (URL) -> CaptureReceiptLog? = { CaptureReceiptLog.defaultLog(for: $0) }
    ) {
        guard let log = receiptLogProvider(store.rootDirectory) else { return }
        log.append(
            CaptureReceipt(
                method: method,
                reactionID: reaction.id,
                itemKind: "item",
                itemCount: 0,
                outcome: .failed,
                errorCode: CaptureReceipt.ErrorCategory.classify(error)
            ),
            storeID: store.identity,
            sessionKey: NativeMessagingHost.storePath(of: store.rootDirectory)
        )
    }
}
