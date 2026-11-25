import CryptoKit
import Foundation
import Testing
@testable import LikeButtonCore
@testable import LikeButtonMacOS

@Suite struct OfflineLicenseVerifierTests {
    private func signKey(payload: LicensePayload, privateKey: Curve25519.Signing.PrivateKey) throws -> String {
        let payloadData = try JSONEncoder().encode(payload)
        let payloadSegment = OfflineLicenseVerifier.encodeBase64URL(payloadData)
        let message = Data("\(OfflineLicenseVerifier.keyPrefix).\(payloadSegment)".utf8)
        let signature = try privateKey.signature(for: message)
        let signatureSegment = OfflineLicenseVerifier.encodeBase64URL(signature)
        return "\(OfflineLicenseVerifier.keyPrefix).\(payloadSegment).\(signatureSegment)"
    }

    @Test func nilPublicKeyIsOpenSourceAndUnconfigured() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ulb-license-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let verifier = OfflineLicenseVerifier(publicKeyBase64: nil, licenseFile: directory.appending(path: "license.key"))
        #expect(verifier.isConfigured == false)
        #expect(verifier.status == .openSource)
        #expect(verifier.isUnlocked(.ocr) == false)
        #expect(throws: LicenseError.unconfigured) {
            try verifier.activate(key: "ULB1.a.b")
        }
    }

    @Test func validEd25519KeyActivatesPersistsAndRejectsTamperingOrWrongKey() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ulb-license-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let licenseFile = directory.appending(path: "license.key")

        let signingKey = Curve25519.Signing.PrivateKey()
        let publicKeyBase64 = signingKey.publicKey.rawRepresentation.base64EncodedString()
        let otherKey = Curve25519.Signing.PrivateKey()

        let verifier = OfflineLicenseVerifier(publicKeyBase64: publicKeyBase64, licenseFile: licenseFile)
        #expect(verifier.isConfigured == true)
        #expect(verifier.status == .unlicensed)

        let payload = LicensePayload(email: "buyer@example.com", edition: "v1", issuedAt: "2026-11-25T00:00:00Z")
        let validKey = try signKey(payload: payload, privateKey: signingKey)
        let activated = try verifier.activate(key: "  \(validKey)\n")
        #expect(activated == .licensed(edition: "v1", email: "buyer@example.com"))
        #expect(verifier.isUnlocked(.ocr) == true)

        // Fresh verifier reads persisted key from disk cleanly without any network call.
        let reloaded = OfflineLicenseVerifier(publicKeyBase64: publicKeyBase64, licenseFile: licenseFile)
        #expect(reloaded.status == .licensed(edition: "v1", email: "buyer@example.com"))

        // Wrong public key rejects persisted key and reports unlicensed.
        let wrongVerifier = OfflineLicenseVerifier(
            publicKeyBase64: otherKey.publicKey.rawRepresentation.base64EncodedString(),
            licenseFile: licenseFile
        )
        #expect(wrongVerifier.status == .unlicensed)
        #expect(wrongVerifier.isUnlocked(.ocr) == false)

        // Tampered payload segment fails signature verification.
        let tamperedPayload = OfflineLicenseVerifier.encodeBase64URL(
            try JSONEncoder().encode(LicensePayload(email: "attacker@example.com", edition: "v1", issuedAt: "2026-11-25T00:00:00Z"))
        )
        let parts = validKey.split(separator: ".").map(String.init)
        let tamperedKey = "\(parts[0]).\(tamperedPayload).\(parts[2])"
        #expect(throws: LicenseError.invalidSignature) {
            try verifier.activate(key: tamperedKey)
        }

        // Unsupported major edition is rejected even with valid signature.
        let wrongEditionKey = try signKey(
            payload: LicensePayload(email: nil, edition: "v2", issuedAt: "2026-11-25T00:00:00Z"),
            privateKey: signingKey
        )
        #expect(throws: LicenseError.unsupportedEdition("v2")) {
            try verifier.activate(key: wrongEditionKey)
        }

        // Clearing removes persisted key and locks capabilities again.
        try verifier.clear()
        #expect(verifier.status == .unlicensed)
        #expect(verifier.isUnlocked(.ocr) == false)
    }
}
