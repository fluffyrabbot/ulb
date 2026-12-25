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
    private static let appleDeclaration = #"<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">"#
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
        static let productPrice = "ULBProductPrice"
        static let productCurrency = "ULBProductCurrency"
        static let productBrand = "ULBProductBrand"
        static let productMerchant = "ULBProductMerchant"
        static let productSKU = "ULBProductSKU"
        static let productAvailability = "ULBProductAvailability"

        static let all: [String] = [
            recordedAt, method, externalReaction, title, sourceURL, pageURL, pageTitle,
            applicationIdentifier, applicationName, productPrice, productCurrency,
            productBrand, productMerchant, productSKU, productAvailability,
        ]
        static let byLowercased: [String: String] = Dictionary(uniqueKeysWithValues: all.map { ($0.lowercased(), $0) })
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
        [propertyListExtension, internetShortcutExtension, "desktop"].contains(filenameExtension.lowercased())
    }

    /// The contents of a new link file, in the form `filenameExtension` names, carrying
    /// native provenance keys in both `.webloc` and `.url` formats.
    static func contents(linkingTo url: URL, record: StoreCodec.Record? = nil) throws -> Data {
        guard allowedTargetURL(from: url.absoluteString) != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        #if canImport(Darwin)
        var plist: [String: String] = ["URL": url.absoluteString]
        if let record {
            for (key, value) in provenanceFields(of: record) {
                plist[key] = value
            }
        }
        guard plist.values.allSatisfy({ value in
            value.unicodeScalars.allSatisfy { scalar in
                switch scalar.value {
                case 9, 10, 13, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: true
                default: false
                }
            }
        }) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        let xml = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let data = Data(String(decoding: xml, as: UTF8.self).replacingOccurrences(of: appleDeclaration, with: "").utf8)
        guard data.count <= maximumFileSize else { throw CocoaError(.fileWriteOutOfSpace) }
        return data
        #else
        return try internetShortcut(linkingTo: url, record: record)
        #endif
    }

    private static func provenanceFields(of record: StoreCodec.Record) -> [(String, String)] {
        var fields: [(String, String)] = []
        let captured = Date.fromUnixMilliseconds(record.captureDate)
        fields.append((ProvenanceKey.recordedAt, Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(captured)))
        let provenance = record.provenance
        if let method = provenance.method { fields.append((ProvenanceKey.method, method.rawValue)) }
        if let externalReaction = provenance.externalReaction { fields.append((ProvenanceKey.externalReaction, externalReaction)) }
        if let title = provenance.title { fields.append((ProvenanceKey.title, title)) }
        if let sourceURL = provenance.sourceURL { fields.append((ProvenanceKey.sourceURL, sourceURL.absoluteString)) }
        if let pageURL = provenance.pageURL { fields.append((ProvenanceKey.pageURL, pageURL.absoluteString)) }
        if let pageTitle = provenance.pageTitle { fields.append((ProvenanceKey.pageTitle, pageTitle)) }
        if let applicationIdentifier = provenance.application?.identifier {
            fields.append((ProvenanceKey.applicationIdentifier, applicationIdentifier))
        }
        if let applicationName = provenance.application?.name {
            fields.append((ProvenanceKey.applicationName, applicationName))
        }
        if let product = provenance.product?.sanitized() {
            if let price = product.price { fields.append((ProvenanceKey.productPrice, price)) }
            if let currency = product.currency { fields.append((ProvenanceKey.productCurrency, currency)) }
            if let brand = product.brand { fields.append((ProvenanceKey.productBrand, brand)) }
            if let merchant = product.merchant { fields.append((ProvenanceKey.productMerchant, merchant)) }
            if let sku = product.sku { fields.append((ProvenanceKey.productSKU, sku)) }
            if let availability = product.availability { fields.append((ProvenanceKey.productAvailability, availability)) }
        }
        return fields
    }

    /// An Internet shortcut: an `InternetShortcut` section whose `URL` key is the address,
    /// optionally carrying single-line ULB provenance keys so ownership survives xattr stripping.
    static func internetShortcut(linkingTo url: URL, record: StoreCodec.Record? = nil) throws -> Data {
        guard allowedTargetURL(from: url.absoluteString) != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        var lines = ["[InternetShortcut]", "URL=\(url.absoluteString)"]
        if let record {
            for (key, value) in provenanceFields(of: record) {
                let sanitized = value
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .controlCharacters)
                guard !sanitized.isEmpty, sanitized.rangeOfCharacter(from: .controlCharacters) == nil else { continue }
                let candidate = "\(key)=\(sanitized)"
                let projectedBytes = (lines.joined(separator: "\r\n").utf8.count) + 2 + candidate.utf8.count + 2
                guard projectedBytes <= maximumFileSize else { break }
                lines.append(candidate)
            }
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// Reads a link file's URL and any embedded `.webloc`/`.url` provenance metadata in one bounded pass.
    static func read(from file: URL) -> Contents? {
        let fileExtension = file.pathExtension.lowercased()
        switch fileExtension {
        case propertyListExtension:
            guard let data = readBoundedData(from: file),
                  let list = propertyList(data),
                  let address = list["URL"] as? String,
                  let target = allowedTargetURL(from: address)
            else { return nil }
            let (provenance, captureDate) = readMetadata(from: list)
            return Contents(url: target, provenance: provenance, captureDate: captureDate)
        case internetShortcutExtension, "desktop":
            guard let data = readBoundedData(from: file),
                  let text = String(data: data, encoding: .utf8)
            else { return nil }
            return readShortcut(text, desktop: fileExtension == "desktop")
        default:
            return nil
        }
    }

    private static func readBoundedData(from file: URL) -> Data? {
        try? VerifiedPath.localData(file, limit: maximumFileSize)
    }

    private static func propertyList(_ data: Data) -> [String: Any]? {
        var input = data
        if !data.starts(with: Data("bplist00".utf8)) {
            guard var xml = String(data: data, encoding: .utf8), !xml.contains("\0"),
                  xml.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<")
            else { return nil }
            // Strip Apple's inert header before parsing legacy Finder shortcuts.
            xml = xml.replacingOccurrences(of: appleDeclaration, with: "")
            guard !xml.localizedCaseInsensitiveContains("<!DOCTYPE"),
                  !xml.localizedCaseInsensitiveContains("<!ENTITY")
            else { return nil }
            input = Data(xml.utf8)
        }
        return try? PropertyListSerialization.propertyList(from: input, options: [], format: nil) as? [String: Any]
    }

    private static func readShortcut(_ text: String, desktop: Bool) -> Contents? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let section = desktop ? "[desktop entry]" : "[internetshortcut]"
        var found = false
        var address: String?
        var isLink = !desktop
        var metadata: [String: Any] = [:]
        for line in normalized.components(separatedBy: "\n") {
            guard line.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            let field = line.trimmingCharacters(in: .whitespaces)
            if field.hasPrefix("[") {
                if found { return nil }
                found = field.lowercased() == section
            } else if found && !field.isEmpty {
                let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { return nil }
                let key = pair[0].trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(pair[1])
                switch key {
                case "url":
                    guard address == nil else { return nil }
                    address = value
                case "type" where desktop:
                    guard !isLink, value == "Link" else { return nil }
                    isLink = true
                case "idlist", "iconindex":
                    guard !desktop, address == nil else { return nil }
                case "name", "comment", "icon":
                    guard desktop else { return nil }
                default:
                    guard !desktop, let canonicalKey = ProvenanceKey.byLowercased[key], metadata[canonicalKey] == nil else {
                        return nil
                    }
                    metadata[canonicalKey] = value
                }
            }
        }
        guard isLink, let address, let target = allowedTargetURL(from: address) else { return nil }
        let (provenance, captureDate) = metadata.isEmpty ? (nil, nil) : readMetadata(from: metadata)
        return Contents(url: target, provenance: provenance, captureDate: captureDate)
    }

    /// Permits `http`/`https` web addresses and local-only `file:` references (for dropped folders),
    /// rejecting dangerous custom schemes (`ssh:`, `smb:`, `vnc:`, `javascript:`) and UNC remote file hosts.
    static func allowedTargetURL(from raw: String) -> URL? {
        guard raw.rangeOfCharacter(from: .controlCharacters) == nil,
              raw.removingPercentEncoding?.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        if let web = WebURL(string: raw, maximumByteLength: maximumURLByteLength, trimWhitespace: true)?.url {
            return web
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maximumURLByteLength,
              let url = URL(string: trimmed), url.isFileURL
        else { return nil }
        let host = url.host(percentEncoded: false)?.lowercased() ?? ""
        let path = url.path(percentEncoded: false)
        guard host.isEmpty || host == "localhost", path.hasPrefix("/"), !path.hasPrefix("//"),
              !path.contains("\\") else { return nil }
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
        let product = ProductSnapshot(
            price: nonEmptyString(plist[ProvenanceKey.productPrice]),
            currency: nonEmptyString(plist[ProvenanceKey.productCurrency]),
            brand: nonEmptyString(plist[ProvenanceKey.productBrand]),
            merchant: nonEmptyString(plist[ProvenanceKey.productMerchant]),
            sku: nonEmptyString(plist[ProvenanceKey.productSKU]),
            availability: nonEmptyString(plist[ProvenanceKey.productAvailability])
        ).sanitized()
        let hasProvenance = method != nil
            || externalReaction != nil
            || application != nil
            || sourceURL != nil
            || title != nil
            || pageURL != nil
            || pageTitle != nil
            || product != nil
        let provenance = hasProvenance
            ? Provenance(
                method: method,
                externalReaction: externalReaction,
                application: application,
                sourceURL: sourceURL,
                title: title,
                pageURL: pageURL,
                pageTitle: pageTitle,
                product: product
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
