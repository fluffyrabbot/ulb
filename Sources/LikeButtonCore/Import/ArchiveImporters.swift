// SPDX-License-Identifier: MIT

import Foundation

/// Reads the entries of a bookmarks file or of a site's export of one's reactions.
public enum ArchiveImporter: Sendable {
    package static let maximumBytes = 16 * 1024 * 1024
    static let maximumRecords = 50_000

    package static func readFile(_ url: URL) throws -> Data {
        try VerifiedPath.data(url, limit: maximumBytes)
    }

    static func checkSize(_ data: Data) throws {
        guard data.count <= maximumBytes else { throw CocoaError(.fileReadTooLarge) }
    }

    static func checkRecords(_ count: Int) throws {
        guard count <= maximumRecords else { throw ArchiveImportError.malformedArchive("Too many records.") }
    }

    private static func validJSONStructure(_ data: Data) -> Bool {
        var quoted = false
        var escaped = false
        var depth = 0
        var separators = 0
        for byte in data {
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
            } else {
                switch byte {
                case 34: quoted = true
                case 91, 123:
                    depth += 1
                    if depth > 64 { return false }
                case 93, 125:
                    depth -= 1
                    if depth < 0 { return false }
                case 44:
                    separators += 1
                    if separators > maximumRecords * 32 { return false }
                default: break
                }
            }
        }
        return depth == 0 && !quoted
    }

    static func json(_ data: Data) throws -> Any {
        guard validJSONStructure(data) else { throw ArchiveImportError.malformedArchive("Invalid or excessive JSON nesting or size.") }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// Loads an archive from a file or (for Discord Data Packages) a channel directory,
    /// returning the resolved format and parsed entries.
    public static func load(
        from url: URL,
        preferredFormat: ArchiveImportFormat? = nil,
        defaultDate: Date = Date()
    ) throws -> (format: ArchiveImportFormat, archive: ParsedArchive) {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory),
           isDirectory.boolValue
        {
            return (.discordArchiveJSON, try DiscordArchiveParser.load(from: url, defaultDate: defaultDate))
        }
        let data = try readFile(url)
        let format = detectFormat(fileName: url.lastPathComponent, data: data) ?? preferredFormat ?? .bookmarksHTML
        if format == .discordArchiveJSON {
            return (.discordArchiveJSON, try DiscordArchiveParser.load(from: url, preloadedData: data, defaultDate: defaultDate))
        }
        return (format, try parse(data, format: format, defaultDate: defaultDate))
    }

    /// - Parameter defaultDate: the date of an entry whose record gives none.
    public static func parse(
        _ data: Data,
        format: ArchiveImportFormat,
        defaultDate: Date = Date()
    ) throws -> ParsedArchive {
        switch format {
        case .bookmarksHTML:
            try NetscapeBookmarkParser.parse(data, defaultDate: defaultDate)
        case .xLikesJS:
            try XLikeArchiveParser.parse(data, defaultDate: defaultDate)
        case .githubStarsJSON:
            try GitHubStarsParser.parse(data, defaultDate: defaultDate)
        case .blueskyLikesJSON:
            try BlueskyLikesParser.parse(data, defaultDate: defaultDate)
        case .discordArchiveJSON:
            try DiscordArchiveParser.parse(data, defaultDate: defaultDate)
        }
    }

    public static func detectFormat(fileName: String, data: Data) -> ArchiveImportFormat? {
        guard data.count <= maximumBytes else { return nil }
        let lower = fileName.lowercased()
        if lower.hasSuffix(".html") || lower.hasSuffix(".htm") {
            return .bookmarksHTML
        }
        if lower.hasSuffix(".js") || lower.contains("like.js") {
            return .xLikesJS
        }
        if DiscordArchiveParser.matches(fileName: fileName, data: data) {
            return .discordArchiveJSON
        }
        let sample = String(decoding: data.prefix(8192), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if sample.hasPrefix("window.YTD.like") {
            return .xLikesJS
        }
        if sample.hasPrefix("<!DOCTYPE NETSCAPE-Bookmark-file") || sample.localizedCaseInsensitiveContains("<DL>") {
            return .bookmarksHTML
        }
        if sample.hasPrefix("{") {
            if sample.contains("\"feed\"") || sample.contains("\"records\"") {
                return .blueskyLikesJSON
            }
        } else if sample.hasPrefix("[") {
            if sample.contains("\"like\"") || sample.contains("\"tweetId\"") {
                return .xLikesJS
            }
            if sample.contains("\"repo\"") || sample.contains("\"full_name\"") {
                return .githubStarsJSON
            }
        }
        if let json = try? ArchiveImporter.json(data) {
            if let dict = json as? [String: Any], dict["feed"] != nil || dict["records"] != nil {
                return .blueskyLikesJSON
            }
            if let array = json as? [[String: Any]], let first = array.first {
                if first["like"] != nil || first["tweetId"] != nil {
                    return .xLikesJS
                }
                if first["repo"] != nil || first["full_name"] != nil {
                    return .githubStarsJSON
                }
            }
        }
        return nil
    }

    static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw) {
            return date
        }
        return try? Date.ISO8601FormatStyle().parse(raw)
    }
}

/// Parses Chrome, Safari, and Firefox Netscape Bookmark HTML exports.
public enum NetscapeBookmarkParser: Sendable {
    private static let anchorExpression = try! NSRegularExpression(
        pattern: #"<a\b((?:"[^"]*"|'[^']*'|[^'">])*)>(.*?)</a>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    private static let folderTag = try! NSRegularExpression(pattern: #"<(/?)DL\b[^>]*>"#, options: [.caseInsensitive])
    private static let hrefExpression = try! NSRegularExpression(
        pattern: #"\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#,
        options: [.caseInsensitive]
    )
    private static let addDateExpression = try! NSRegularExpression(
        pattern: #"\badd_date\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#,
        options: [.caseInsensitive]
    )
    private static let entityExpression = try! NSRegularExpression(pattern: #"&(#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z]+);"#)
    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
    ]

    /// The file's links to web pages; a link to anything else, as a bookmarklet, is left out.
    public static func parse(_ data: Data, defaultDate: Date = Date()) throws -> ParsedArchive {
        try ArchiveImporter.checkSize(data)
        guard let html = String(data: data, encoding: .utf8) else {
            throw ArchiveImportError.invalidEncoding
        }
        let nsHTML = html as NSString
        let range = NSRange(location: 0, length: nsHTML.length)
        var depth = 0
        folderTag.enumerateMatches(in: html, range: range) { match, _, stop in
            guard let match else { return }
            depth = match.range(at: 1).length == 0 ? depth + 1 : max(0, depth - 1)
            if depth > 64 { stop.pointee = true }
        }
        guard depth <= 64 else { throw ArchiveImportError.malformedArchive("Excessive bookmark folder nesting.") }
        var matches: [NSTextCheckingResult] = []
        anchorExpression.enumerateMatches(in: html, range: range) { match, _, stop in
            if let match { matches.append(match) }
            if matches.count > ArchiveImporter.maximumRecords { stop.pointee = true }
        }
        var archive = ParsedArchive()
        try ArchiveImporter.checkRecords(matches.count)
        for match in matches {
            let attrs = nsHTML.substring(with: match.range(at: 1))
            let rawTitle = nsHTML.substring(with: match.range(at: 2))
            guard let rawHref = attributeValue(matching: hrefExpression, in: attrs),
                  let url = WebURL(string: unescapeHTML(rawHref), maximumByteLength: LinkFile.maximumURLByteLength, trimWhitespace: true)?.url
            else {
                archive.leftOutCount += 1
                continue
            }

            let captureDate: Date
            if let rawAddDate = attributeValue(matching: addDateExpression, in: attrs),
               let seconds = Double(rawAddDate), abs(seconds) < 9e15
            {
                captureDate = Date(timeIntervalSince1970: seconds)
            } else {
                captureDate = defaultDate
            }

            let cleanedTitle = unescapeHTML(rawTitle)
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")

            archive.entries.append(ImportedEntry(
                url: url,
                title: cleanedTitle.isEmpty ? nil : cleanedTitle,
                captureDate: captureDate
            ))
        }
        return archive
    }

    private static func attributeValue(matching regex: NSRegularExpression, in attributes: String) -> String? {
        let nsAttrs = attributes as NSString
        guard let match = regex.firstMatch(in: attributes, range: NSRange(location: 0, length: nsAttrs.length)) else {
            return nil
        }
        for group in 1...3 {
            let range = match.range(at: group)
            if range.location != NSNotFound {
                return nsAttrs.substring(with: range)
            }
        }
        return nil
    }

    /// `text` with its character references replaced by the characters they stand
    /// for, each read once: `&amp;lt;` is `&lt;`, not `<`. One not known is kept as it is.
    static func unescapeHTML(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let ns = text as NSString
        var output = ""
        var position = 0
        for match in entityExpression.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            output += ns.substring(with: NSRange(location: position, length: match.range.location - position))
            let name = ns.substring(with: match.range(at: 1))
            output += character(named: name) ?? ns.substring(with: match.range)
            position = match.range.location + match.range.length
        }
        output += ns.substring(from: position)
        return output
    }

    private static func character(named name: String) -> String? {
        guard name.hasPrefix("#") else { return namedEntities[name.lowercased()] }
        let digits = name.dropFirst()
        let codePoint = digits.first == "x" || digits.first == "X"
            ? UInt32(digits.dropFirst(), radix: 16)
            : UInt32(digits, radix: 10)
        return codePoint.flatMap(UnicodeScalar.init).map { String($0) }
    }
}

/// Reads X's `like.js` export (`window.YTD.like.partN = [...]`) or the same JSON array alone.
public enum XLikeArchiveParser: Sendable {
    /// X post Snowflake epoch (milliseconds encoded in bits above the lower 22 bits).
    private static let postNumberEpoch = Date(timeIntervalSince1970: 1_288_834_974.657)

    /// The export gives no date a like was given, so each is dated as its post was,
    /// which the post's number says; a post numbered before X numbered them by time is
    /// dated `defaultDate`.
    public static func parse(_ data: Data, defaultDate: Date = Date()) throws -> ParsedArchive {
        try ArchiveImporter.checkSize(data)
        guard var raw = String(data: data, encoding: .utf8) else {
            throw ArchiveImportError.invalidEncoding
        }
        raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let equalsIndex = raw.firstIndex(of: "="), raw[..<equalsIndex].contains("window.YTD") {
            raw = String(raw[raw.index(after: equalsIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.hasSuffix(";") {
                raw.removeLast()
            }
        }
        guard let object = try? ArchiveImporter.json(Data(raw.utf8)),
              let array = object as? [[String: Any]]
        else {
            throw ArchiveImportError.malformedArchive("Expected X likes JSON array.")
        }

        var archive = ParsedArchive()
        try ArchiveImporter.checkRecords(array.count)
        for element in array {
            let payload = (element["like"] as? [String: Any]) ?? element
            let postNumber = (payload["tweetId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let expanded = (payload["expandedUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fullText = (payload["fullText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let firstLine = fullText?.split(whereSeparator: \.isNewline).first.map(String.init)
            let title = firstLine.map { String($0.prefix(80)) } ?? "X post \(postNumber)"
            let text = fullText?.isEmpty == false ? fullText : nil
            let date = postDate(ofNumber: postNumber) ?? defaultDate
            // The post at its expanded address, which names its author, or else at the
            // address X gives any post by its number alone.
            let addresses = [expanded.flatMap(URL.init(string:)), URL(string: "https://x.com/i/web/status/\(postNumber)")]
            let entry = addresses.lazy.compactMap { $0 }.compactMap {
                ImportedEntry(recording: .likeOnX, at: $0, title: title, text: text, captureDate: date)
            }.first { $0.external?.subject.key == postNumber }
            guard let entry else {
                archive.leftOutCount += 1
                continue
            }
            archive.entries.append(entry)
        }
        return archive
    }

    /// When the post numbered `number` was posted; nil for a number that is not a
    /// post's, or one given before X numbered posts by time.
    static func postDate(ofNumber number: String) -> Date? {
        guard let value = UInt64(number) else { return nil }
        let milliseconds = value >> 22
        guard milliseconds >= 86_400_000 else { return nil }
        return postNumberEpoch.addingTimeInterval(Double(milliseconds) / 1000)
    }
}

/// Reads GitHub's list of starred repositories, as its REST API gives it, with or
/// without the date of each star (`application/vnd.github.star+json`).
public enum GitHubStarsParser: Sendable {
    public static func parse(_ data: Data, defaultDate: Date = Date()) throws -> ParsedArchive {
        try ArchiveImporter.checkSize(data)
        guard let _ = String(data: data, encoding: .utf8) else {
            throw ArchiveImportError.invalidEncoding
        }
        guard let object = try? ArchiveImporter.json(data),
              let array = object as? [[String: Any]]
        else {
            throw ArchiveImportError.malformedArchive("Expected GitHub stars JSON array.")
        }

        var archive = ParsedArchive()
        try ArchiveImporter.checkRecords(array.count)
        for element in array {
            let repo = (element["repo"] as? [String: Any]) ?? element
            let fullName = (repo["full_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let starredAt = ArchiveImporter.parseISO8601(element["starred_at"] as? String)
                ?? ArchiveImporter.parseISO8601(repo["created_at"] as? String)
                ?? defaultDate
            let description = (repo["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (description?.isEmpty == false) ? "\(fullName) — \(description!)" : fullName

            guard !fullName.isEmpty,
                  let url = (repo["html_url"] as? String).flatMap(URL.init(string:)),
                  let entry = ImportedEntry(recording: .starOnGitHub, at: url, title: title, captureDate: starredAt)
            else {
                archive.leftOutCount += 1
                continue
            }
            archive.entries.append(entry)
        }
        return archive
    }
}

/// Reads Bluesky's list of one's likes, as `app.bsky.feed.getActorLikes` or
/// `com.atproto.repo.listRecords` gives it.
public enum BlueskyLikesParser: Sendable {
    public static func parse(_ data: Data, defaultDate: Date = Date()) throws -> ParsedArchive {
        try ArchiveImporter.checkSize(data)
        guard let _ = String(data: data, encoding: .utf8) else {
            throw ArchiveImportError.invalidEncoding
        }
        guard let dict = (try? ArchiveImporter.json(data)) as? [String: Any] else {
            throw ArchiveImportError.malformedArchive("Expected Bluesky likes JSON object.")
        }

        var archive = ParsedArchive()
        if let feed = dict["feed"] as? [[String: Any]] {
            try ArchiveImporter.checkRecords(feed.count)
            for item in feed {
                guard let post = item["post"] as? [String: Any],
                      let uri = post["uri"] as? String,
                      let parsedURI = parseAtURI(uri)
                else {
                    archive.leftOutCount += 1
                    continue
                }
                let author = post["author"] as? [String: Any]
                let repository = parsedURI.repo.hasPrefix("did:") ? parsedURI.repo : (author?["did"] as? String) ?? parsedURI.repo
                let record = post["record"] as? [String: Any]
                let text = (record?["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let createdAt = ArchiveImporter.parseISO8601(record?["createdAt"] as? String) ?? defaultDate
                let authorPrefix = (author?["handle"] as? String).map { "@\($0)" } ?? "Bluesky post"
                let snippet = text?.split(whereSeparator: \.isNewline).first.map { "\(authorPrefix): \($0)" } ?? authorPrefix

                guard let postURL = URL(string: "https://bsky.app/profile/\(repository)/post/\(parsedURI.rkey)"),
                      let entry = ImportedEntry(
                          recording: .likeOnBluesky, at: postURL,
                          title: String(snippet.prefix(80)), text: text?.isEmpty == false ? text : nil, captureDate: createdAt
                      )
                else {
                    archive.leftOutCount += 1
                    continue
                }
                archive.entries.append(entry)
            }
            return archive
        }

        if let records = dict["records"] as? [[String: Any]] {
            try ArchiveImporter.checkRecords(records.count)
            for record in records {
                let value = record["value"] as? [String: Any]
                let subject = value?["subject"] as? [String: Any]
                let createdAt = ArchiveImporter.parseISO8601(value?["createdAt"] as? String) ?? defaultDate
                guard let subjectURI = subject?["uri"] as? String,
                      let parsed = parseAtURI(subjectURI),
                      let postURL = URL(string: "https://bsky.app/profile/\(parsed.repo)/post/\(parsed.rkey)"),
                      let entry = ImportedEntry(
                          recording: .likeOnBluesky, at: postURL, title: "Bluesky post \(parsed.rkey)", captureDate: createdAt
                      )
                else {
                    archive.leftOutCount += 1
                    continue
                }
                archive.entries.append(entry)
            }
            return archive
        }

        throw ArchiveImportError.malformedArchive("Missing feed or records array in Bluesky JSON.")
    }

    private static func parseAtURI(_ uri: String) -> (repo: String, rkey: String)? {
        guard uri.hasPrefix("at://") else { return nil }
        let parts = uri.dropFirst("at://".count).split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[1] == "app.bsky.feed.post" else { return nil }
        return (parts[0], parts[2])
    }
}
