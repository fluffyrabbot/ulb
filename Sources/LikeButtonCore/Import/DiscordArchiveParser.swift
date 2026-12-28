// SPDX-License-Identifier: MIT

import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// Parses offline Discord archives:
/// 1. Official Discord Data Package channel directories (`Messages/c<id>/messages.json` or
///    legacy `messages.csv` paired with optional `channel.json` and parent `index.json`).
/// 2. Third-party single-channel JSON exports (such as DiscordChatExporter).
///
/// Strictly offline (zero network access), bounded cumulatively by `ArchiveImporter.maximumBytes`
/// and `ArchiveImporter.maximumRecords`, and never persists ephemeral Discord CDN signature
/// parameters (`ex`, `is`, `hm`).
public enum DiscordArchiveParser: Sendable {
    public static let dataPackageNotice = "Discord Data Package (your sent messages only)"
    public static let channelExportNotice = "DiscordChatExporter export (may include messages from other authors)"

    private struct ChannelContext: Sendable {
        var guildIdentifier: String?
        var channelIdentifier: String?
        var channelName: String?
        var guildName: String?

        func permalink(forMessage messageIdentifier: String) -> URL? {
            guard let guildIdentifier,
                  let channelIdentifier,
                  (guildIdentifier == "@me" || DiscordAddress.isValidSnowflake(guildIdentifier)),
                  DiscordAddress.isValidSnowflake(channelIdentifier),
                  DiscordAddress.isValidSnowflake(messageIdentifier)
            else { return nil }
            return URL(string: "https://discord.com/channels/\(guildIdentifier)/\(channelIdentifier)/\(messageIdentifier)")
        }

        func deduplicationKey(forMessage messageIdentifier: String) -> String {
            if let channelIdentifier, DiscordAddress.isValidSnowflake(channelIdentifier) {
                return "discord:\(channelIdentifier)/\(messageIdentifier)"
            }
            return "discord-message:\(messageIdentifier)"
        }

        var suggestedFolderName: String? {
            guard let raw = channelName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return nil
            }
            return raw.hasPrefix("#") ? raw : "#\(raw)"
        }
    }

    /// Loads a Discord archive from either a Data Package channel directory (`c<id>/`) or a
    /// standalone `.json`/`.csv` file (automatically reading verified sibling `channel.json` and
    /// parent `index.json` when present for `messages.json` / `messages.csv`).
    public static func load(from url: URL, defaultDate: Date = Date()) throws -> ParsedArchive {
        try load(from: url, preloadedData: nil, defaultDate: defaultDate)
    }

    static func load(from url: URL, preloadedData: Data?, defaultDate: Date = Date()) throws -> ParsedArchive {
        var remainingBytes = ArchiveImporter.maximumBytes
        if preloadedData == nil {
            var isDirectory: ObjCBool = false
            let path = url.path(percentEncoded: false)
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                throw CocoaError(.fileReadNoSuchFile)
            }

            if isDirectory.boolValue {
                try VerifiedPath.ensureDirectory(url)
                let jsonFile = url.appending(path: "messages.json", directoryHint: .notDirectory)
                let csvFile = url.appending(path: "messages.csv", directoryHint: .notDirectory)
                let primaryFile: URL
                if FileManager.default.fileExists(atPath: jsonFile.path(percentEncoded: false)) {
                    primaryFile = jsonFile
                } else if FileManager.default.fileExists(atPath: csvFile.path(percentEncoded: false)) {
                    primaryFile = csvFile
                } else {
                    throw ArchiveImportError.malformedArchive("The selected folder does not contain messages.json or messages.csv.")
                }
                let context = try loadSiblingContext(in: url, remainingBytes: &remainingBytes)
                let data = try readBounded(primaryFile, remainingBytes: &remainingBytes)
                return try parse(data, fileName: primaryFile.lastPathComponent, context: context, defaultDate: defaultDate)
            }
        }

        let lowerName = url.lastPathComponent.lowercased()
        var context = ChannelContext()
        if let preloadedData {
            guard preloadedData.count <= remainingBytes else { throw CocoaError(.fileReadTooLarge) }
            remainingBytes -= preloadedData.count
            if lowerName == "messages.json" || lowerName == "messages.csv" {
                let parent = url.deletingLastPathComponent()
                context = try loadSiblingContext(in: parent, remainingBytes: &remainingBytes)
            }
            return try parse(preloadedData, fileName: url.lastPathComponent, context: context, defaultDate: defaultDate)
        }
        if lowerName == "messages.json" || lowerName == "messages.csv" {
            let parent = url.deletingLastPathComponent()
            context = try loadSiblingContext(in: parent, remainingBytes: &remainingBytes)
        }
        let data = try readBounded(url, remainingBytes: &remainingBytes)
        return try parse(data, fileName: url.lastPathComponent, context: context, defaultDate: defaultDate)
    }

    /// Parses raw bytes of a Discord Data Package (`messages.json` / `messages.csv`) or a
    /// DiscordChatExporter channel JSON file without reading sibling files.
    public static func parse(_ data: Data, fileName: String = "", defaultDate: Date = Date()) throws -> ParsedArchive {
        try ArchiveImporter.checkSize(data)
        return try parse(data, fileName: fileName, context: ChannelContext(), defaultDate: defaultDate)
    }

    /// Detects whether `data` (and optional `fileName`) is a supported Discord archive format.
    static func matches(fileName: String, data: Data) -> Bool {
        guard data.count <= ArchiveImporter.maximumBytes else { return false }
        let lower = fileName.lowercased()
        let sample = String(decoding: data.prefix(8192), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if lower.hasSuffix(".csv") || sample.hasPrefix("ID,Timestamp,Contents,Attachments") {
            let firstLine = sample.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let normalized = firstLine.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}\r "))
            return normalized == "ID,Timestamp,Contents,Attachments"
        }
        if sample.hasPrefix("{") {
            if sample.contains("\"messages\"") && sample.contains("\"channel\"") {
                return true
            }
        } else if sample.hasPrefix("[") {
            if sample.contains("\"ID\"") && sample.contains("\"Timestamp\"") && sample.contains("\"Contents\"") {
                return true
            }
        }
        if let json = try? ArchiveImporter.json(data) {
            if let dict = json as? [String: Any], dict["channel"] is [String: Any], dict["messages"] is [[String: Any]] {
                return true
            }
            if let array = json as? [[String: Any]], let first = array.first {
                if first["ID"] != nil && first["Timestamp"] != nil && first["Contents"] != nil {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Dispatch & Context Loading

    private static func parse(
        _ data: Data,
        fileName: String,
        context: ChannelContext,
        defaultDate: Date
    ) throws -> ParsedArchive {
        let lower = fileName.lowercased()
        let trimmedSample = String(decoding: data.prefix(256), as: UTF8.self)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))

        if lower.hasSuffix(".csv") || trimmedSample.hasPrefix("ID,Timestamp,Contents,Attachments") {
            return try parseDataPackageCSV(data, context: context, defaultDate: defaultDate)
        }

        let object = try ArchiveImporter.json(data)
        if let dict = object as? [String: Any],
           dict["messages"] is [[String: Any]]
        {
            return try parseChannelExportJSON(dict, defaultDate: defaultDate)
        }
        if let rows = object as? [[String: Any]] {
            return try parseDataPackageJSON(rows, context: context, defaultDate: defaultDate)
        }
        throw ArchiveImportError.malformedArchive("Expected a Discord Data Package (messages.json / messages.csv) or channel export JSON.")
    }

    private static func readBounded(_ url: URL, remainingBytes: inout Int) throws -> Data {
        guard remainingBytes > 0 else {
            throw CocoaError(.fileReadTooLarge)
        }
        let data = try VerifiedPath.data(url, limit: remainingBytes)
        remainingBytes -= data.count
        return data
    }

    private static func loadSiblingContext(in directory: URL, remainingBytes: inout Int) throws -> ChannelContext {
        var context = ChannelContext()
        let folderName = directory.lastPathComponent
        if folderName.hasPrefix("c") {
            let candidate = String(folderName.dropFirst())
            if DiscordAddress.isValidSnowflake(candidate) {
                context.channelIdentifier = candidate
            }
        }

        let channelFile = directory.appending(path: "channel.json", directoryHint: .notDirectory)
        if FileManager.default.fileExists(atPath: channelFile.path(percentEncoded: false)) {
            let data = try readBounded(channelFile, remainingBytes: &remainingBytes)
            if let dict = try ArchiveImporter.json(data) as? [String: Any] {
                if let id = snowflakeString(dict["id"]) {
                    context.channelIdentifier = id
                }
                if let name = nonEmptyString(dict["name"]) {
                    context.channelName = name
                }
                let rawType = stringOrInt(dict["type"])
                if rawType == "DM" || rawType == "GROUP_DM" || rawType == "1" || rawType == "3" {
                    context.guildIdentifier = "@me"
                } else if let guild = dict["guild"] as? [String: Any] {
                    if let guildID = snowflakeString(guild["id"]) {
                        context.guildIdentifier = guildID
                    }
                    if let guildName = nonEmptyString(guild["name"]) {
                        context.guildName = guildName
                    }
                }
            }
        }

        if context.channelName == nil, let channelID = context.channelIdentifier {
            let indexFile = directory.deletingLastPathComponent().appending(path: "index.json", directoryHint: .notDirectory)
            if FileManager.default.fileExists(atPath: indexFile.path(percentEncoded: false)) {
                if let data = try? readBounded(indexFile, remainingBytes: &remainingBytes),
                   let index = try? ArchiveImporter.json(data) as? [String: Any],
                   let label = nonEmptyString(index[channelID])
                {
                    context.channelName = label
                }
            }
        }

        return context
    }

    // MARK: - Producer 1: Official Discord Data Package (JSON & Legacy CSV)

    private static func parseDataPackageJSON(
        _ rows: [[String: Any]],
        context: ChannelContext,
        defaultDate: Date
    ) throws -> ParsedArchive {
        try ArchiveImporter.checkRecords(rows.count)
        var archive = ParsedArchive(
            suggestedFolderName: context.suggestedFolderName,
            sourceNotice: Self.dataPackageNotice
        )
        for row in rows {
            let messageID = snowflakeString(row["ID"]) ?? snowflakeString(row["id"])
            let rawContents = nonEmptyString(row["Contents"]) ?? nonEmptyString(row["contents"]) ?? ""
            let rawTimestamp = nonEmptyString(row["Timestamp"]) ?? nonEmptyString(row["timestamp"])
            let attachmentURLs = extractAttachmentURLs(from: row["Attachments"] ?? row["attachments"])
            appendMessageEntry(
                messageID: messageID,
                author: nil,
                contents: rawContents,
                attachmentLabels: attachmentURLs,
                embedLines: [],
                date: parseDiscordDate(rawTimestamp) ?? defaultDate,
                context: context,
                to: &archive
            )
        }
        return archive
    }

    private static func parseDataPackageCSV(
        _ data: Data,
        context: ChannelContext,
        defaultDate: Date
    ) throws -> ParsedArchive {
        guard var text = String(data: data, encoding: .utf8) else {
            throw ArchiveImportError.invalidEncoding
        }
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        let rows = try parseRFC4180CSV(text, maximumRows: ArchiveImporter.maximumRecords + 1)
        guard let header = rows.first,
              header.count >= 4,
              header[0].trimmingCharacters(in: .whitespaces) == "ID",
              header[1].trimmingCharacters(in: .whitespaces) == "Timestamp",
              header[2].trimmingCharacters(in: .whitespaces) == "Contents",
              header[3].trimmingCharacters(in: .whitespaces) == "Attachments"
        else {
            throw ArchiveImportError.malformedArchive("Expected Discord CSV header ID,Timestamp,Contents,Attachments.")
        }
        let dataRows = rows.dropFirst()
        try ArchiveImporter.checkRecords(dataRows.count)

        var archive = ParsedArchive(
            suggestedFolderName: context.suggestedFolderName,
            sourceNotice: Self.dataPackageNotice
        )
        for row in dataRows {
            guard row.count >= 3 else {
                archive.leftOutCount += 1
                continue
            }
            let messageID = snowflakeString(row[0])
            let rawTimestamp = nonEmptyString(row[1])
            let rawContents = row[2].trimmingCharacters(in: .whitespacesAndNewlines)
            let rawAttachments = row.count >= 4 ? row[3] : ""
            let attachmentLabels = extractAttachmentURLs(from: rawAttachments)
            appendMessageEntry(
                messageID: messageID,
                author: nil,
                contents: rawContents,
                attachmentLabels: attachmentLabels,
                embedLines: [],
                date: parseDiscordDate(rawTimestamp) ?? defaultDate,
                context: context,
                to: &archive
            )
        }
        return archive
    }

    // MARK: - Producer 2: DiscordChatExporter Single-Channel JSON

    private static func parseChannelExportJSON(
        _ root: [String: Any],
        defaultDate: Date
    ) throws -> ParsedArchive {
        guard let messages = root["messages"] as? [[String: Any]] else {
            throw ArchiveImportError.malformedArchive("Missing Discord messages array.")
        }
        try ArchiveImporter.checkRecords(messages.count)

        var context = ChannelContext()
        if let channel = root["channel"] as? [String: Any] {
            context.channelIdentifier = snowflakeString(channel["id"])
            context.channelName = nonEmptyString(channel["name"])
            let channelType = nonEmptyString(channel["type"])?.lowercased() ?? ""
            if channelType.contains("direct") {
                context.guildIdentifier = "@me"
            }
        }
        if context.guildIdentifier == nil, let guild = root["guild"] as? [String: Any] {
            let rawGuildID = stringOrInt(guild["id"])
            if rawGuildID == "0" {
                context.guildIdentifier = "@me"
            } else if let guildID = snowflakeString(guild["id"]) {
                context.guildIdentifier = guildID
            }
            context.guildName = nonEmptyString(guild["name"])
        }

        var archive = ParsedArchive(
            suggestedFolderName: context.suggestedFolderName,
            sourceNotice: Self.channelExportNotice
        )
        for message in messages {
            let messageID = snowflakeString(message["id"])
            let contents = nonEmptyString(message["content"]) ?? ""
            let rawTimestamp = nonEmptyString(message["timestamp"])
            let authorDict = message["author"] as? [String: Any]
            let author = nonEmptyString(authorDict?["nickname"]) ?? nonEmptyString(authorDict?["name"])

            var attachmentLabels: [String] = []
            if let attachments = message["attachments"] as? [[String: Any]] {
                for attachment in attachments {
                    if let fileName = nonEmptyString(attachment["fileName"]) {
                        attachmentLabels.append(fileName)
                    } else if let rawURL = nonEmptyString(attachment["url"]), let url = URL(string: rawURL) {
                        attachmentLabels.append(sanitizedAttachmentLabel(for: url))
                    }
                }
            }

            var embedLines: [String] = []
            if let embeds = message["embeds"] as? [[String: Any]] {
                for embed in embeds {
                    let embedTitle = nonEmptyString(embed["title"])
                    let embedDescription = nonEmptyString(embed["description"])
                    let rawEmbedURL = nonEmptyString(embed["url"]).flatMap(URL.init(string:))
                    let safeEmbedURL: String? = rawEmbedURL.flatMap { url in
                        guard WebURL(url) != nil, !DiscordAddress.containsSignedAttachmentToken(url) else { return nil }
                        return DiscordAddress.sanitizingProvenanceURL(url).absoluteString
                    }
                    let parts = [embedTitle, embedDescription, safeEmbedURL].compactMap { $0 }
                    if !parts.isEmpty {
                        embedLines.append(parts.joined(separator: " — "))
                    }
                }
            }

            appendMessageEntry(
                messageID: messageID,
                author: author,
                contents: contents,
                attachmentLabels: attachmentLabels,
                embedLines: embedLines,
                date: parseDiscordDate(rawTimestamp) ?? defaultDate,
                context: context,
                to: &archive
            )
        }
        return archive
    }

    // MARK: - Entry Assembly

    private static func appendMessageEntry(
        messageID: String?,
        author: String?,
        contents: String,
        attachmentLabels: [String],
        embedLines: [String],
        date: Date,
        context: ChannelContext,
        to archive: inout ParsedArchive
    ) {
        let trimmedContents = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContents.isEmpty || !attachmentLabels.isEmpty || !embedLines.isEmpty else {
            archive.leftOutCount += 1
            return
        }

        let permalink = messageID.flatMap { context.permalink(forMessage: $0) }
        let dedupKey = messageID.map { context.deduplicationKey(forMessage: $0) }

        // A standalone external web link with no extra prose or attachments imports cleanly as a bookmark.
        if attachmentLabels.isEmpty,
           embedLines.isEmpty,
           let standaloneURL = standaloneExternalWebURL(in: trimmedContents)
        {
            let title = context.suggestedFolderName.map { folder in
                if let author { return "\(author) in \(folder)" }
                return folder
            } ?? author
            archive.entries.append(ImportedEntry(
                url: standaloneURL,
                pageURL: permalink,
                deduplicationKey: dedupKey,
                title: title,
                text: nil,
                captureDate: date
            ))
            return
        }

        var bodyLines: [String] = []
        if !trimmedContents.isEmpty {
            let safeContents = redactSignedDiscordTokens(in: trimmedContents)
            if let author {
                bodyLines.append("\(author): \(safeContents)")
            } else {
                bodyLines.append(safeContents)
            }
        }
        for embed in embedLines {
            bodyLines.append(embed)
        }
        for label in attachmentLabels {
            bodyLines.append("[Attachment: \(label)]")
        }

        let fullText = bodyLines.joined(separator: "\n")
        let titleBase = summaryTitle(
            contents: trimmedContents,
            author: author,
            attachmentLabels: attachmentLabels,
            channelName: context.suggestedFolderName
        )

        archive.entries.append(ImportedEntry(
            url: permalink,
            pageURL: permalink,
            deduplicationKey: dedupKey,
            title: titleBase,
            text: fullText,
            captureDate: date
        ))
    }

    private static func standaloneExternalWebURL(in text: String) -> URL? {
        guard !text.contains(where: \.isWhitespace) else { return nil }
        let stripped = text.hasPrefix("<") && text.hasSuffix(">")
            ? String(text.dropFirst().dropLast())
            : text
        guard let web = WebURL(string: stripped, maximumByteLength: LinkFile.maximumURLByteLength, trimWhitespace: true),
              !DiscordAddress.containsSignedAttachmentToken(web.url),
              DiscordAddress.attachment(from: web.url) == nil
        else { return nil }
        return DiscordAddress.sanitizingProvenanceURL(web.url)
    }

    private static let urlTokenRegex = try! NSRegularExpression(
        pattern: #"https?://[^\s<>"'`\)\]]+"#,
        options: [.caseInsensitive]
    )

    private static func redactSignedDiscordTokens(in text: String) -> String {
        guard text.contains("http://") || text.contains("https://") else { return text }
        let nsText = text as NSString
        let matches = urlTokenRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }
        var result = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            var end = range.upperBound
            while end > range.lowerBound {
                let previous = result.index(before: end)
                let character = result[previous]
                if character == "." || character == "," || character == ";" || character == "!" || character == "?" {
                    end = previous
                } else {
                    break
                }
            }
            let urlRange = range.lowerBound..<end
            let raw = String(result[urlRange])
            guard let url = URL(string: raw),
                  DiscordAddress.containsSignedAttachmentToken(url)
            else { continue }
            result.replaceSubrange(urlRange, with: DiscordAddress.sanitizingProvenanceURL(url).absoluteString)
        }
        return result
    }

    private static func extractAttachmentURLs(from raw: Any?) -> [String] {
        var urls: [String] = []
        if let text = raw as? String {
            for token in text.split(whereSeparator: { $0.isWhitespace || $0 == "," }) {
                let piece = String(token)
                if let url = URL(string: piece) {
                    urls.append(sanitizedAttachmentLabel(for: url))
                } else if !piece.isEmpty {
                    urls.append(piece)
                }
            }
        } else if let array = raw as? [String] {
            for item in array {
                if let url = URL(string: item) {
                    urls.append(sanitizedAttachmentLabel(for: url))
                } else if !item.isEmpty {
                    urls.append(item)
                }
            }
        }
        return urls
    }

    private static func sanitizedAttachmentLabel(for url: URL) -> String {
        if let attachment = DiscordAddress.attachment(from: url) {
            return attachment.fileName
        }
        let clean = DiscordAddress.sanitizingProvenanceURL(url)
        let last = clean.lastPathComponent
        return last.isEmpty ? clean.absoluteString : last
    }

    private static func summaryTitle(
        contents: String,
        author: String?,
        attachmentLabels: [String],
        channelName: String?
    ) -> String {
        let firstLine = contents
            .split(whereSeparator: \.isNewline)
            .first
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : redactSignedDiscordTokens(in: $0) }
        let rawTitle: String
        if let firstLine {
            let prefix = author.map { "\($0) — " } ?? ""
            rawTitle = String((prefix + firstLine).prefix(120))
        } else if let firstAttachment = attachmentLabels.first {
            rawTitle = firstAttachment
        } else if let channelName {
            rawTitle = "Discord message in \(channelName)"
        } else {
            rawTitle = "Discord message"
        }
        return rawTitle
    }

    // MARK: - Low-Level Parsing Helpers

    private static func isJSONBoolean(_ raw: Any?) -> Bool {
        #if canImport(CoreFoundation)
        if let number = raw as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID()
        }
        return false
        #else
        return raw is Bool
        #endif
    }

    private static func snowflakeString(_ raw: Any?) -> String? {
        if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return DiscordAddress.isValidSnowflake(trimmed) ? trimmed : nil
        }
        if !isJSONBoolean(raw), let number = raw as? NSNumber {
            let value = String(number.uint64Value)
            return DiscordAddress.isValidSnowflake(value) ? value : nil
        }
        return nil
    }

    private static func stringOrInt(_ raw: Any?) -> String? {
        if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if !isJSONBoolean(raw), let number = raw as? NSNumber {
            return String(number.int64Value)
        }
        return nil
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let text = raw as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseDiscordDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let iso = ArchiveImporter.parseISO8601(raw) {
            return iso
        }
        // Official Discord Data Package timestamps use "YYYY-MM-DD HH:mm:ss" in UTC.
        let isoNormalized = raw.replacingOccurrences(of: " ", with: "T") + "Z"
        return ArchiveImporter.parseISO8601(isoNormalized)
    }

    private static func parseRFC4180CSV(_ text: String, maximumRows: Int) throws -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var field = ""
        var inQuotes = false
        var index = text.startIndex

        while index < text.endIndex {
            let character = text[index]
            if inQuotes {
                if character == "\"" {
                    let next = text.index(after: index)
                    if next < text.endIndex && text[next] == "\"" {
                        field.append("\"")
                        index = text.index(after: next)
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(character)
                }
            } else {
                switch character {
                case "\"":
                    if field.isEmpty {
                        inQuotes = true
                    } else {
                        field.append(character)
                    }
                case ",":
                    currentRow.append(field)
                    field = ""
                case "\r\n", "\r", "\n":
                    currentRow.append(field)
                    field = ""
                    if !(currentRow.count == 1 && currentRow[0].isEmpty) {
                        rows.append(currentRow)
                        if rows.count > maximumRows {
                            throw ArchiveImportError.malformedArchive("Too many records.")
                        }
                    }
                    currentRow = []
                default:
                    field.append(character)
                }
            }
            index = text.index(after: index)
        }
        if inQuotes {
            throw ArchiveImportError.malformedArchive("Unterminated quoted CSV field.")
        }
        if !field.isEmpty || !currentRow.isEmpty {
            currentRow.append(field)
            rows.append(currentRow)
        }
        return rows
    }
}
