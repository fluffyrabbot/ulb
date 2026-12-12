// SPDX-License-Identifier: MIT

import Foundation

/// Persists visual groupings of external reactions in `.reaction-groups`.
package struct ReactionGroupRepository: Sendable {
    static let reactionGroupsFileName = ".reaction-groups"
    static let reactionGroupsVersion = 1

    let rootDirectory: URL
    let lock: StoreLock
    let reactions: ReactionRepository
    let isFileDataless: @Sendable (URL) -> Bool

    var reactionGroupsFile: URL { rootDirectory.appending(path: Self.reactionGroupsFileName) }

    init(
        rootDirectory: URL,
        lock: StoreLock,
        reactions: ReactionRepository,
        isFileDataless: @escaping @Sendable (URL) -> Bool = FileAvailability.isDataless
    ) {
        self.rootDirectory = rootDirectory
        self.lock = lock
        self.reactions = reactions
        self.isFileDataless = isFileDataless
    }

    func recordedReactionGroups() -> [ReactionGroup] {
        loadReactionGroups().value ?? []
    }

    private func loadReactionGroups() -> StoreMetadataRead<[ReactionGroup]> {
        StoreMetadataRead.read(reactionGroupsFile, isDataless: isFileDataless) { data in
            struct Version: Decodable { let version: Int }
            guard let version = try? StoreCodec.decoder.decode(Version.self, from: data) else { return .damaged }
            guard version.version == Self.reactionGroupsVersion else { return .unsupported }
            guard let record = try? StoreCodec.decoder.decode(StoreCodec.ReactionGroupsRecord.self, from: data) else {
                return .damaged
            }
            return .loaded(record.groups)
        }
    }

    private func groupsForMutation() throws -> [ReactionGroup] {
        try loadReactionGroups().valueForMutation(at: reactionGroupsFile) ?? []
    }

    func writeReactionGroups(_ groups: [ReactionGroup]) throws {
        let record = StoreCodec.ReactionGroupsRecord(version: Self.reactionGroupsVersion, groups: groups)
        try FileCoordination.write(
            try StoreCodec.encoder.encode(record),
            to: reactionGroupsFile,
            coordinate: FileAvailability.isUbiquitous(rootDirectory)
        )
    }

    func reactionGroups() -> [ReactionGroup] {
        reactionGroups(among: reactions.reactions())
    }

    func reactionGroups(among currentReactions: [Reaction]) -> [ReactionGroup] {
        let external = Set(currentReactions.filter(\.isExternal).map(\.id))
        return recordedReactionGroups().compactMap { group in
            let members = group.members.filter(external.contains)
            return members.count > 1 ? ReactionGroup(id: group.id, members: members) : nil
        }
    }

    @discardableResult
    func groupReactions(_ identifiers: [ReactionID], with target: ReactionID) throws -> ReactionGroup? {
        try lock.ensureNotBeingMoved()
        try VerifiedPath.ensureDirectory(rootDirectory, create: true)
        return try lock.withLock {
            try reactions.verifyRecordsForMutation()
            let external = Set(reactions.reactions().filter(\.isExternal).map(\.id))
            guard external.contains(target) else { throw StoreError.unknownReaction(target) }
            var groups = try groupsForMutation()
            let destination = groups.first { $0.members.contains(target) }
            var joining: [ReactionID] = []
            for identifier in identifiers where external.contains(identifier) && identifier != target {
                guard destination?.members.contains(identifier) != true, !joining.contains(identifier) else { continue }
                joining.append(identifier)
            }
            guard !joining.isEmpty else { return reactionGroups().first { $0.members.contains(target) } }

            for index in groups.indices where groups[index].id != destination?.id {
                groups[index].members.removeAll(where: joining.contains)
            }
            let grouped: ReactionGroup
            if let destination, let index = groups.firstIndex(where: { $0.id == destination.id }) {
                groups[index].members += joining
                grouped = groups[index]
            } else {
                grouped = ReactionGroup(
                    id: ReactionGroupID("group-\(UUID().uuidString.lowercased())"),
                    members: [target] + joining
                )
                groups.append(grouped)
            }
            try writeReactionGroups(groups.filter { $0.members.count > 1 })
            return reactionGroups().first { $0.id == grouped.id }
        }
    }

    func removeReactionFromGroup(_ identifier: ReactionID) throws {
        try lock.ensureNotBeingMoved()
        try VerifiedPath.ensureDirectory(rootDirectory, create: true)
        try lock.withLock {
            var groups = try groupsForMutation()
            guard groups.contains(where: { $0.members.contains(identifier) }) else { return }
            for index in groups.indices { groups[index].members.removeAll { $0 == identifier } }
            try writeReactionGroups(groups.filter { $0.members.count > 1 })
        }
    }

    func removeReactionGroup(_ identifier: ReactionGroupID) throws {
        try lock.ensureNotBeingMoved()
        try VerifiedPath.ensureDirectory(rootDirectory, create: true)
        try lock.withLock {
            let groups = try groupsForMutation()
            guard groups.contains(where: { $0.id == identifier }) else { return }
            try writeReactionGroups(groups.filter { $0.id != identifier })
        }
    }
}
