import CryptoKit
import Foundation
import LikeButtonCore
import LikeButtonHost

/// Errors raised when validating or storing an offline Ed25519 license key.
public enum LicenseError: Error, LocalizedError, Equatable {
    case unconfigured
    case invalidFormat
    case invalidSignature
    case invalidPayload
    case unsupportedEdition(String)

    public var errorDescription: String? {
        switch self {
        case .unconfigured: "Licensing is not configured in this build."
        case .invalidFormat: "The license key format is not recognized."
        case .invalidSignature: "The license key signature could not be verified."
        case .invalidPayload: "The license key payload could not be read."
        case .unsupportedEdition(let edition): "The license edition '\(edition)' is not valid for this version."
        }
    }
}

/// Signed payload carried inside an offline `ULB1.<payload>.<signature>` license key.
public struct LicensePayload: Codable, Sendable, Equatable {
    public var email: String?
    public var edition: String
    public var issuedAt: String

    public init(email: String? = nil, edition: String, issuedAt: String) {
        self.email = email
        self.edition = edition
        self.issuedAt = issuedAt
    }
}

/// Stateless 100%-offline Ed25519 license verifier backed by Apple `CryptoKit`.
/// Never performs outbound network requests; when no public key is embedded in `Info.plist`,
/// reports `.openSource` and leaves all Pro gates unconfigured.
public final class OfflineLicenseVerifier: LicenseProviding, @unchecked Sendable {
    public static let infoDictionaryKey = "ULBLicensePublicKey"
    public static let defaultLicenseFileName = "license.key"
    static let keyPrefix = "ULB1"

    private let publicKey: Curve25519.Signing.PublicKey?
    public let licenseFile: URL
    private let lock = NSLock()

    public var isConfigured: Bool { publicKey != nil }

    public convenience init(bundle: Bundle = .main, licenseFile: URL? = nil) {
        let rawKey = bundle.object(forInfoDictionaryKey: Self.infoDictionaryKey) as? String
        self.init(publicKeyBase64: rawKey, licenseFile: licenseFile)
    }

    public init(publicKeyBase64: String?, licenseFile: URL? = nil) {
        if let valid = UpdateConfiguration.validPublicEDKey(from: publicKeyBase64),
           let raw = Data(base64Encoded: valid),
           let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
        {
            self.publicKey = key
        } else {
            self.publicKey = nil
        }
        self.licenseFile = licenseFile ?? BrowserIntegration.supportDirectory()
            .appending(path: "\(StoreLocation.reverseDomainName)/\(Self.defaultLicenseFileName)")
    }

    public var status: LicenseStatus {
        guard let publicKey else { return .openSource }
        let stored: String? = lock.withLock {
            try? String(contentsOf: licenseFile, encoding: .utf8)
        }
        guard let stored else { return .unlicensed }
        guard let payload = try? Self.verify(stored, using: publicKey) else { return .unlicensed }
        return .licensed(edition: payload.edition, email: payload.email)
    }

    public func isUnlocked(_ capability: ProCapability) -> Bool {
        guard case .licensed = status else { return false }
        return true
    }

    @discardableResult
    public func activate(key: String) throws -> LicenseStatus {
        guard let publicKey else { throw LicenseError.unconfigured }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = try Self.verify(trimmed, using: publicKey)
        try lock.withLock {
            try FileManager.default.createDirectory(at: licenseFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(trimmed.utf8).write(to: licenseFile, options: .atomic)
        }
        return .licensed(edition: payload.edition, email: payload.email)
    }

    public func clear() throws {
        try lock.withLock {
            guard FileManager.default.fileExists(atPath: licenseFile.path(percentEncoded: false)) else { return }
            try FileManager.default.removeItem(at: licenseFile)
        }
    }

    static func verify(_ rawKey: String, using publicKey: Curve25519.Signing.PublicKey) throws -> LicensePayload {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == keyPrefix else { throw LicenseError.invalidFormat }
        guard let payloadData = decodeBase64URL(parts[1]),
              let signatureData = decodeBase64URL(parts[2]),
              signatureData.count == 64
        else { throw LicenseError.invalidFormat }

        let signedMessage = Data("\(keyPrefix).\(parts[1])".utf8)
        guard publicKey.isValidSignature(signatureData, for: signedMessage) else {
            throw LicenseError.invalidSignature
        }

        let payload: LicensePayload
        do {
            payload = try JSONDecoder().decode(LicensePayload.self, from: payloadData)
        } catch {
            throw LicenseError.invalidPayload
        }
        guard !payload.edition.isEmpty, !payload.issuedAt.isEmpty else {
            throw LicenseError.invalidPayload
        }
        guard payload.edition == "v1" || payload.edition.hasPrefix("v1.") else {
            throw LicenseError.unsupportedEdition(payload.edition)
        }
        return payload
    }

    static func encodeBase64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase64URL(_ string: String) -> Data? {
        guard !string.isEmpty else { return nil }
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
}
