// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import SafariBridgeTransport
import SafariServices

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
            if let group = SafariBridgeLocation.appGroupIdentifier(in: .main),
               let socketURL = SafariBridgeLocation.socketURL(forAppGroup: group)
            {
                reply = await SafariBridgeClient(socketURL: socketURL).send(message: boxedMessage.value)
            } else {
                reply = [
                    "ok": false,
                    "notConnected": true,
                    "error": "Safari extension App Group (\(SafariBridgeLocation.appGroupInfoKey)) is not configured in this build. Rebuild Universal Like Button with a signing team to connect Safari.",
                ]
            }
            let response = NSExtensionItem()
            response.userInfo = [SFExtensionMessageKey: reply]
            boxedContext.value.completeRequest(returningItems: [response], completionHandler: nil)
        }
    }
}
