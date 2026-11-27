// SPDX-License-Identifier: MIT

import Foundation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// Platform-specific uniform type identifier and extension lookups.
enum PlatformTypes {
    static func isImage(typeIdentifier: String) -> Bool {
        #if canImport(UniformTypeIdentifiers)
        return UTType(typeIdentifier)?.conforms(to: .image) ?? false
        #else
        return false
        #endif
    }

    static func isImage(filenameExtension: String) -> Bool {
        #if canImport(UniformTypeIdentifiers)
        return UTType(filenameExtension: filenameExtension)?.conforms(to: .image) ?? false
        #else
        return false
        #endif
    }

    static func filenameExtension(ofTypeIdentifier typeIdentifier: String) -> String? {
        #if canImport(UniformTypeIdentifiers)
        return UTType(typeIdentifier)?.preferredFilenameExtension
        #else
        return nil
        #endif
    }

    static func typeIdentifier(ofMediaType mediaType: String) -> String? {
        #if canImport(UniformTypeIdentifiers)
        guard let type = UTType(mimeType: mediaType), type.conforms(to: .image) else { return nil }
        return type.identifier
        #else
        return nil
        #endif
    }

    static func isVideo(filenameExtension: String) -> Bool {
        #if canImport(UniformTypeIdentifiers)
        guard let type = UTType(filenameExtension: filenameExtension) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
        #else
        return false
        #endif
    }
}
