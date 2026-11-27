// SPDX-License-Identifier: MIT

import Foundation

/// A link kept as a file that the platform's file manager opens in a browser.
///
/// Apple platforms have the `.webloc` file, a property list holding the address under
/// `URL`. Windows has the `.url` file, an Internet shortcut, which Linux desktops and
/// the Finder open too. A new link is written in the form its own platform opens;
/// both forms are read on every platform, so a store carried from one to another keeps
/// its links.
enum LinkFile {
    static let propertyListExtension = "webloc"
    static let internetShortcutExtension = "url"
    static let maximumFileSize = 64 * 1024
    static let maximumURLByteLength = 8192

    enum ProvenanceKey {
        static let recordedAt = "ULBRecordedAt"
        static let method = "ULBMethod"
        static let externalReaction = "ULBExternalReaction"
        static let title = "ULBTitle"
        static let sourceURL = "ULBSourceURL"
        static let pageURL = "ULBPageURL"
        static let pageTitle = "ULBPageTitle"
        static let applicationIdentifier = "ULBApplicationIdentifier"
        static let applicationName = "ULBApplicationName"
    }

    struct Contents: Equatable, Sendable {
        let url: URL
        let provenance: Provenance?
        let captureDate: Date?
    }

    /// The extension of the file a new link is written to on this platform.
    static var filenameExtension: String {
        #if canImport(Darwin)
        propertyListExtension
        #else
        internetShortcutExtension
        #endif
    }

    /// Whether files with this extension, in any case, are read as links.
    static func isLink(filenameExtension: String) -> Bool {
        [propertyListExtension, internetShortcutExtension].contains(filenameExtension.lowercased())
    }

    /// The contents of a new link file, in the form `filenameExtension` names, carrying
    /// native top-level provenance keys when encoded as `.webloc`.
    static func contents(linkingTo url: URL, record: StoreCodec.Record? = nil) throws -> Data {
        #if canImport(Darwin)
        var plist: [String: String] = ["URL": url.absoluteString]
        if let record {
            let captured = Date.fromUnixMilliseconds(record.captureDate)
            plist[ProvenanceKey.recordedAt] = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(captured)
            let provenance = record.provenance
            if let method = provenance.method { plist[ProvenanceKey.method] = method.rawValue }
            if let externalReaction = provenance.externalReaction { plist[ProvenanceKey.externalReaction] = externalReaction }
            if let title = provenance.title { plist[ProvenanceKey.title] = title }
            if let sourceURL = provenance.sourceURL { plist[ProvenanceKey.sourceURL] = sourceURL.absoluteString }
            if let pageURL = provenance.pageURL { plist[ProvenanceKey.pageURL] = pageURL.absoluteString }
            if let pageTitle = provenance.pageTitle { plist[ProvenanceKey.pageTitle] = pageTitle }
            if let applicationIdentifier = provenance.application?.identifier {
                plist[ProvenanceKey.applicationIdentifier] = applicationIdentifier
            }
            if let applicationName = provenance.application?.name {
                plist[ProvenanceKey.applicationName] = applicationName
            }
        }
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        #else
        return internetShortcut(linkingTo: url)
        #endif
    }

    /// An Internet shortcut: an `InternetShortcut` section whose `URL` key is the address.
    static func internetShortcut(linkingTo url: URL) -> Data {
        Data("[InternetShortcut]\r\nURL=\(url.absoluteString)\r\n".utf8)
    }

    /// Reads a link file's URL and any embedded `.webloc` provenance metadata in one bounded pass.
    static func read(from file: URL) -> Contents? {
        let fileExtension = file.pathExtension.lowercased()
        switch fileExtension {
        case propertyListExtension:
            guard let data = readBoundedData(from: file),
                  let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let address = list["URL"] as? String,
                  let target = allowedTargetURL(from: address)
            else { return nil }
            let (provenance, captureDate) = readMetadata(from: list)
            return Contents(url: target, provenance: provenance, captureDate: captureDate)
        case internetShortcutExtension:
            guard let data = readBoundedData(from: file),
                  let text = String(data: data, encoding: .utf8),
                  let address = INIParser.value(forKey: "URL", inSection: "InternetShortcut", of: text),
                  let target = allowedTargetURL(from: address)
            else { return nil }
            return Contents(url: target, provenance: nil, captureDate: nil)
        default:
            return nil
        }
    }

    private static func readBoundedData(from file: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maximumFileSize + 1),
              data.count <= maximumFileSize
        else { return nil }
        return data
    }

    /// Permits `http`/`https` web addresses and local-only `file:` references (for dropped folders),
    /// rejecting dangerous custom schemes (`ssh:`, `smb:`, `vnc:`, `javascript:`) and UNC remote file hosts.
    static func allowedTargetURL(from raw: String) -> URL? {
        if let web = WebURL(string: raw, maximumByteLength: maximumURLByteLength, trimWhitespace: true)?.url {
            return web
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maximumURLByteLength,
              let url = URL(string: trimmed), url.isFileURL
        else { return nil }
        let host = url.host(percentEncoded: false)?.lowercased() ?? ""
        guard host.isEmpty || host == "localhost" else { return nil }
        return url
    }

    /// The address a link file holds, read in the form its extension names; nil when
    /// the file cannot be read as that form.
    static func url(in file: URL) -> URL? {
        read(from: file)?.url
    }

    private static func readMetadata(from plist: [String: Any]) -> (provenance: Provenance?, captureDate: Date?) {
        let captureDate = parseDate(plist[ProvenanceKey.recordedAt])
        let method = (plist[ProvenanceKey.method] as? String).flatMap(Provenance.Method.init(rawValue:))
        let externalReaction = nonEmptyString(plist[ProvenanceKey.externalReaction])
        let title = nonEmptyString(plist[ProvenanceKey.title])
        let sourceURL = nonEmptyString(plist[ProvenanceKey.sourceURL]).flatMap { WebURL(string: $0, trimWhitespace: true)?.url }
        let pageURL = nonEmptyString(plist[ProvenanceKey.pageURL]).flatMap { WebURL(string: $0, trimWhitespace: true)?.url }
        let pageTitle = nonEmptyString(plist[ProvenanceKey.pageTitle])
        let applicationIdentifier = nonEmptyString(plist[ProvenanceKey.applicationIdentifier])
        let applicationName = nonEmptyString(plist[ProvenanceKey.applicationName])
        let application: SourceApplication? = (applicationIdentifier != nil || applicationName != nil)
            ? SourceApplication(identifier: applicationIdentifier, name: applicationName)
            : nil
        let hasProvenance = method != nil
            || externalReaction != nil
            || application != nil
            || sourceURL != nil
            || title != nil
            || pageURL != nil
            || pageTitle != nil
        let provenance = hasProvenance
            ? Provenance(
                method: method,
                externalReaction: externalReaction,
                application: application,
                sourceURL: sourceURL,
                title: title,
                pageURL: pageURL,
                pageTitle: pageTitle
            )
            : nil
        return (provenance, captureDate)
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }

    private static func parseDate(_ value: Any?) -> Date? {
        if let date = value as? Date { return date }
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let fractional = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(trimmed) {
                return fractional
            }
            if let whole = try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(trimmed) {
                return whole
            }
            return nil
        }
        if let number = value as? NSNumber, !(value is Bool) {
            return Date.fromUnixMilliseconds(number.int64Value)
        }
        return nil
    }
}
