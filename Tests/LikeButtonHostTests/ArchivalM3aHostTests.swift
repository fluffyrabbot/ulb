// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
@testable import LikeButtonHost
import Testing

/// M3a Host tests:
/// - `StoreCommand` registers `replicate` as a headless subcommand (`--dry-run`, `--json`)
/// - `StoreCustodyBuilder` includes `replica-journal.json` in Durable Local Configuration
@Suite struct ArchivalM3aHostTests {
    @Test func cliReplicateCommandRecognizedAndRunsDryRunJSONCleanly() throws {
        #expect(StoreCommand.isNamed(in: ["like-button-host", "replicate", "--dry-run"]))

        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let rootDirectory = temporary.store.rootDirectory

        let outPipe = Pipe()
        let errPipe = Pipe()
        let status = StoreCommand.run(
            arguments: ["like-button-host", "replicate", "--dry-run", "--json", "--store", rootDirectory.nativePath],
            storeDirectory: { HostSettingsStore.explicitStoreLocation(rootDirectory) },
            input: FileHandle.nullDevice,
            output: outPipe.fileHandleForWriting,
            errorOutput: errPipe.fileHandleForWriting
        )
        try outPipe.fileHandleForWriting.close()
        try errPipe.fileHandleForWriting.close()
        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(status == 0)
        let plans = try JSONDecoder().decode([ReplicaBackfillPlan].self, from: Data(stdout.utf8))
        #expect(plans.isEmpty)

        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let custody = StoreCustodyBuilder.build(store: temporary.store, settings: settings)
        #expect(custody.locations.contains { $0.id == "config-replica-journal" && $0.custodyClass == .durableConfiguration })
    }
}
