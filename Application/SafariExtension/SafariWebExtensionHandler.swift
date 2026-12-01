// SPDX-License-Identifier: GPL-3.0-only

import SafariServices
import LikeButtonHost

final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    private struct UncheckedSendable<Value>: @unchecked Sendable {
        let value: Value
    }

    func beginRequest(with context: NSExtensionContext) {
        let message = (context.inputItems.first as? NSExtensionItem)?.userInfo?[SFExtensionMessageKey]
        let boxedContext = UncheckedSendable(value: context)
        let boxedMessage = UncheckedSendable(value: message)
        Task {
            let reply = await SafariWebExtensionBridge.shared.handle(message: boxedMessage.value)
            let response = NSExtensionItem()
            response.userInfo = [SFExtensionMessageKey: reply]
            boxedContext.value.completeRequest(returningItems: [response], completionHandler: nil)
        }
    }
}
