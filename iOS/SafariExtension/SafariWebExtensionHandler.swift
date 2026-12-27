// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonHost
import SafariServices

@objc(SafariWebExtensionHandler)
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    private struct UncheckedSendable<Value>: @unchecked Sendable {
        let value: Value
    }

    func beginRequest(with context: NSExtensionContext) {
        let message = (context.inputItems.first as? NSExtensionItem)?.userInfo?[SFExtensionMessageKey]
        let boxedContext = UncheckedSendable(value: context)
        let boxedMessage = UncheckedSendable(value: message)
        Task {
            let reply: [String: Any]
            switch StoreBookmark.resolveStoreStatus() {
            case .available(let resolved):
                defer { resolved.endAccess() }
                let bridge = SafariWebExtensionBridge(
                    storeDirectory: resolved.directory,
                    settingsFile: resolved.settingsFile,
                    pendingMediaQueueFile: StoreBookmark.pendingMediaQueueFile()
                )
                reply = await bridge.handle(message: boxedMessage.value)
            case .unavailableBookmark(let savedName, let reason):
                let error = StoreBookmark.StoreBookmarkError.unavailableBookmark(savedName: savedName, reason: reason)
                reply = [
                    "ok": false,
                    "error": error.localizedDescription,
                    "retryable": true,
                ]
            }
            let response = NSExtensionItem()
            response.userInfo = [SFExtensionMessageKey: reply]
            boxedContext.value.completeRequest(returningItems: [response], completionHandler: nil)
        }
    }
}
