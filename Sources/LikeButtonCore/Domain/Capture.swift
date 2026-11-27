// SPDX-License-Identifier: MIT

import Foundation

/// One representation of dragged or copied content: a uniform type identifier and its bytes.
///
/// A pasteboard item on macOS and an item provider on iOS both reduce to an ordered
/// list of these, which keeps classification independent of either platform.
public struct Representation: Sendable, Equatable {
    public let typeIdentifier: String
    public let data: Data

    public init(typeIdentifier: String, data: Data) {
        self.typeIdentifier = typeIdentifier
        self.data = data
    }
}

/// Content taken from another application, before it is stored.
public struct Capture: Sendable, Equatable {
    public enum Content: Sendable, Equatable {
        /// Encoded image bytes and the uniform type identifier of their format.
        case image(Data, typeIdentifier: String)
        /// A file on disk; the store copies it.
        case file(URL)
        case link(URL)
        case text(String)
    }

    public var content: Content
    /// The web address the content came from, when the source application supplied one.
    public var sourceURL: URL?
    /// The title the source application supplied for the content or its address.
    public var title: String?
    /// The web address of the page the content was on, when it differs from the content.
    public var pageURL: URL?
    public var pageTitle: String?
    public var product: ProductSnapshot?

    public init(
        content: Content,
        sourceURL: URL? = nil,
        title: String? = nil,
        pageURL: URL? = nil,
        pageTitle: String? = nil,
        product: ProductSnapshot? = nil
    ) {
        self.content = content
        self.sourceURL = sourceURL
        self.title = title
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.product = product
    }
}
