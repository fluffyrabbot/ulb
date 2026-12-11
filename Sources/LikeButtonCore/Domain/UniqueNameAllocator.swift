// SPDX-License-Identifier: MIT

import Foundation

/// Allocates collision-free file names and stable reaction identifiers.
package enum UniqueNameAllocator {
    /// Returns a file name for `copyNumber` (`1` -> `<stem>.<ext>`, `n` -> `<stem> <n>.<ext>`),
    /// ensuring both `<n>` and the extension fit inside the 255-byte component limit.
    package static func fileName(stem: String, copyNumber: Int, fileExtension: String) -> String {
        let suffix = copyNumber == 1 ? "" : " \(copyNumber)"
        return PortableFileName.name(stem: stem, suffix: suffix, fileExtension: fileExtension)
    }

    /// Moves a staged file into `folder` under the first free name (`stem.ext`, `stem 2.ext`, ...),
    /// atomically without replacing any existing file.
    package static func place(
        _ file: URL,
        in folder: URL,
        stem: String,
        fileExtension: String,
        coordinate: Bool = false,
        maximumAttempts: Int = 1000
    ) throws -> URL {
        for number in 1...maximumAttempts {
            let name = fileName(stem: stem, copyNumber: number, fileExtension: fileExtension)
            guard VerifiedPath.isComponent(name) else { throw CocoaError(.fileWriteInvalidFileName) }
            let destination = folder.appending(path: name)
            do {
                try FileCoordination.coordinateMove(from: file, to: destination, coordinate: coordinate) { source, target in
                    try FileManager.default.renameWithoutReplacing(source, to: target)
                }
                return destination
            } catch let error as POSIXError where error.code == .EEXIST {
                continue
            }
        }
        for _ in 0..<16 {
            let suffix = " \(UUID().uuidString.prefix(8).lowercased())"
            let name = PortableFileName.name(stem: stem, suffix: suffix, fileExtension: fileExtension)
            guard VerifiedPath.isComponent(name) else { throw CocoaError(.fileWriteInvalidFileName) }
            let destination = folder.appending(path: name)
            do {
                try FileCoordination.coordinateMove(from: file, to: destination, coordinate: coordinate) { source, target in
                    try FileManager.default.renameWithoutReplacing(source, to: target)
                }
                return destination
            } catch let error as POSIXError where error.code == .EEXIST {
                continue
            }
        }
        throw StoreError.noFreeName(stem)
    }

    /// The identifier a reaction is known by when its folder has no record, as one made in
    /// Finder or the templates: a standard reaction's own for its title, else one made from
    /// the title's letters and digits, numbered when taken. It is in the composed Unicode
    /// form, so it is the same text on every platform.
    package static func reactionIdentifier(title: String, used: inout Set<ReactionID>) -> ReactionID {
        if let standard = Reaction.standard.first(where: { Reaction.isSameTitle($0.title, title) }),
           !used.contains(standard.id) {
            used.insert(standard.id)
            return standard.id
        }
        var slug = ""
        for character in PortableFileName.composed(title).lowercased() {
            if character.isLetter || character.isNumber {
                slug.append(character)
            } else if !slug.isEmpty, slug.last != "-" {
                slug.append("-")
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        if slug.isEmpty { slug = "reaction" }
        var candidate = ReactionID(slug)
        var number = 2
        while used.contains(candidate) {
            candidate = ReactionID("\(slug)-\(number)")
            number += 1
        }
        used.insert(candidate)
        return candidate
    }

    /// The identifier of a reaction added in the application: its own, not made from its
    /// title. A reaction is added under a placeholder title and named afterwards, so an
    /// identifier made from the title would be given again to the next one added once this
    /// one is removed, and with it whatever was allowed for this one, such as a Context
    /// Pack's access.
    package static func addedReactionIdentifier(used: inout Set<ReactionID>) -> ReactionID {
        let letters = Array("abcdefghijkmnpqrstuvwxyz23456789")
        var generator = SystemRandomNumberGenerator()
        var candidate: ReactionID
        repeat {
            let suffix = String((0..<10).map { _ in letters[Int(generator.next(upperBound: UInt(letters.count)))] })
            candidate = ReactionID("reaction-\(suffix)")
        } while used.contains(candidate)
        used.insert(candidate)
        return candidate
    }
}
