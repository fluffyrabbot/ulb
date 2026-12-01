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
            let resolved = StoreBookmark.resolveStore()
            defer { resolved.endAccess() }
            let bridge = SafariWebExtensionBridge(
                storeDirectory: resolved.directory,
                settingsFile: resolved.settingsFile
            )
            let reply = await bridge.handle(message: boxedMessage.value)
            let response = NSExtensionItem()
            response.userInfo = [SFExtensionMessageKey: reply]
            boxedContext.value.completeRequest(returningItems: [response], completionHandler: nil)
        }
    }
}
