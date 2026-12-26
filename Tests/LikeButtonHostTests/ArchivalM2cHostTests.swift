// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
@testable import LikeButtonHost
import Testing

/// M2c Host CLI tests:
/// - `StoreCommand` registers `verify` as a headless subcommand
/// - `export --manifest <file>` + `verify <file> [--json]` exercise all 4 exit statuses (`0`, `1`, `2`, `3`)
@Suite struct ArchivalM2cHostTests {
    @Test func cliExportManifestAndVerifyExerciseAllFourExitStatuses() throws {
        #expect(StoreCommand.isNamed(in: ["like-button-host", "verify", "manifest.json"]))

        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = try #require(temporary.store.reactions().first)
        let saved = try temporary.store.save(
            Capture(content: .text("Verifiable archival record"), title: "Proof"),
            reaction: like,
            method: .clipboard
        )

        let rootDirectory = temporary.store.rootDirectory
        let manifestFile = temporary.directory.appending(path: "archive-manifest.json")

        func runCommand(_ args: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
            let outPipe = Pipe()
            let errPipe = Pipe()
            let status = StoreCommand.run(
                arguments: ["like-button-host"] + args + ["--store", rootDirectory.nativePath],
                storeDirectory: { HostSettingsStore.explicitStoreLocation(rootDirectory) },
                input: FileHandle.nullDevice,
                output: outPipe.fileHandleForWriting,
                errorOutput: errPipe.fileHandleForWriting
            )
            try outPipe.fileHandleForWriting.close()
            try errPipe.fileHandleForWriting.close()
            let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (status, stdout, stderr)
        }

        // 1. export --manifest <file> succeeds with exit code 0.
        let exportRes = try runCommand(["export", "--manifest", manifestFile.nativePath])
        #expect(exportRes.status == 0, "\(exportRes.stderr)")
        #expect(FileManager.default.fileExists(atPath: manifestFile.nativePath))

        // 2. verify <file> --json returns exit code 0 (Verified).
        let verifyOK = try runCommand(["verify", manifestFile.nativePath, "--json"])
        #expect(verifyOK.status == 0, "\(verifyOK.stderr)")
        let reportOK = try JSONDecoder().decode(ArchiveVerificationReport.self, from: Data(verifyOK.stdout.utf8))
        #expect(reportOK.status == .verified)
        #expect(reportOK.verifiedEntryCount == 1)

        // 3. Corrupt saved file -> verify returns exit code 1 (Changed).
        let fileURL = temporary.store.fileURL(of: saved)
        try Data("TAMPERED".utf8).write(to: fileURL)
        let verifyChanged = try runCommand(["verify", manifestFile.nativePath])
        #expect(verifyChanged.status == 1)
        #expect(verifyChanged.stdout.contains("CHANGED"))

        // 4. Unreadable folder -> export --manifest exits 2 (Incomplete), verify exits 2 (Incomplete) on clean file.
        #if os(macOS) || os(Linux)
        if geteuid() != 0 {
            try Data("Verifiable archival record".utf8).write(to: fileURL)
            // Re-generate clean manifest first (with restored contents matching).
            let exportClean = try runCommand(["export", "--manifest", manifestFile.nativePath])
            #expect(exportClean.status == 0)

            let second = try #require(temporary.store.reactions().dropFirst().first)
            let blockedFolder = temporary.store.folder(of: second)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blockedFolder.nativePath)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blockedFolder.nativePath) }

            let incompleteManifest = temporary.directory.appending(path: "incomplete.json")
            let exportInc = try runCommand(["export", "--manifest", incompleteManifest.nativePath])
            #expect(exportInc.status == 2)

            let verifyInc = try runCommand(["verify", incompleteManifest.nativePath])
            #expect(verifyInc.status == 2)
            #expect(verifyInc.stdout.contains("INCOMPLETE"))
        }
        #endif

        // 5. Malformed manifest -> verify exits 3 (Invalid).
        let badManifest = temporary.directory.appending(path: "corrupt-manifest.json")
        try Data("not json".utf8).write(to: badManifest)
        let verifyInvalid = try runCommand(["verify", badManifest.nativePath])
        #expect(verifyInvalid.status == 3)
        #expect(verifyInvalid.stdout.contains("INVALID"))
    }
}
