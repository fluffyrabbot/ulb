// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Security
import SafeFetch

/// Errors raised when reading or writing Discord webhook secret URLs in the macOS login keychain.
enum DiscordWebhookKeychainError: Error, LocalizedError, Equatable {
    case notFound
    case accessDenied
    case interactionNotAllowed
    case invalidStoredURL
    case osStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .notFound:
            String(localized: "The Discord webhook secret is missing from your macOS login keychain. Re-enter the webhook URL in Settings.", bundle: .module)
        case .accessDenied:
            String(localized: "Keychain access to the Discord webhook was denied (or the app signing identity changed after an ad-hoc rebuild). Re-save the webhook URL in Settings.", bundle: .module)
        case .interactionNotAllowed:
            String(localized: "Your macOS login keychain is locked. Unlock your keychain before sending to Discord.", bundle: .module)
        case .invalidStoredURL:
            String(localized: "The stored Discord webhook URL in Keychain is invalid. Re-enter it in Settings.", bundle: .module)
        case .osStatus(let status):
            String(localized: "Keychain operation failed with status \(String(status)).", bundle: .module)
        }
    }
}

/// Abstract secret storage for validated `DiscordWebhookURL` values (GUI-only in `LikeButtonMacOS`).
protocol DiscordWebhookSecretStoring: Sendable {
    func save(_ webhookURL: DiscordWebhookURL, for destinationID: UUID) throws
    func load(for destinationID: UUID) throws -> DiscordWebhookURL
    func delete(for destinationID: UUID) throws
}

/// Stores Discord webhook secret URLs strictly in the user's file-based macOS login keychain
/// (`kSecClassGenericPassword`, matching non-sandboxed Hardened Runtime builds with no entitlements).
///
/// Reachable only from `LikeButtonMacOS` GUI send/settings paths — never linked into
/// `like-button-host`, CLI `export`, `serve-mcp`, or synced Finder store folders.
struct DiscordWebhookKeychain: DiscordWebhookSecretStoring {
    static let defaultService = "com.memorysynchub.universal-like-button.discord-webhooks"

    let service: String

    init(service: String = defaultService) {
        self.service = service
    }

    func save(_ webhookURL: DiscordWebhookURL, for destinationID: UUID) throws {
        let encoded = Data(webhookURL.canonicalStorageURL.absoluteString.utf8)
        let account = destinationID.uuidString
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: encoded,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = encoded
            addQuery[kSecAttrLabel as String] = "Universal Like Button Discord Webhook"
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus == errSecSuccess {
                return
            }
            throw mapStatus(addStatus)
        }
        throw mapStatus(updateStatus)
    }

    func load(for destinationID: UUID) throws -> DiscordWebhookURL {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: destinationID.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            throw mapStatus(status)
        }
        guard let data = result as? Data,
              let string = String(data: data, encoding: .utf8),
              let parsed = DiscordWebhookURL(parsing: string)
        else {
            throw DiscordWebhookKeychainError.invalidStoredURL
        }
        return parsed
    }

    func delete(for destinationID: UUID) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: destinationID.uuidString,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return
        }
        throw mapStatus(status)
    }

    private func mapStatus(_ status: OSStatus) -> DiscordWebhookKeychainError {
        switch status {
        case errSecItemNotFound:
            .notFound
        case errSecAuthFailed, errSecUserCanceled:
            .accessDenied
        case errSecInteractionNotAllowed:
            .interactionNotAllowed
        default:
            .osStatus(status)
        }
    }
}
