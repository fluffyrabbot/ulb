import Foundation

/// Parses personal bookmark HTML and platform export files into normalized `ImportedEntry` records.
public enum ArchiveImporter: Sendable {
    public static func parse(
        _ data: Data,
        format: ArchiveImportFormat,
        defaultDate: Date = Date()
    ) throws -> [ImportedEntry] {
        switch format {
        case .bookmarksHTML:
            try NetscapeBookmarkParser.parse(data, defaultDate: defaultDate)
        case .xLikesJS:
            try XLikeArchiveParser.parse(data, defaultDate: defaultDate)
        case .githubStarsJSON:
            try GitHubStarsParser.parse(data, defaultDate: defaultDate)
        case .blueskyLikesJSON:
            try BlueskyLikesParser.parse(data, defaultDate: defaultDate)
        }
    }

    public static func detectFormat(fileName: String, data: Data) -> ArchiveImportFormat? {
        let lower = fileName.lowercased()
        if lower.hasSuffix(".html") || lower.hasSuffix(".htm") {
            return .bookmarksHTML
        }
        if lower.hasSuffix(".js") || lower.contains("like.js") {
            return .xLikesJS
        }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("window.YTD.like") {
            return .xLikesJS
        }
        if trimmed.hasPrefix("<!DOCTYPE NETSCAPE-Bookmark-file") || trimmed.localizedCaseInsensitiveContains("<DL>") {
            return .bookmarksHTML
        }
        if let json = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) {
            if let dict = json as? [String: Any] {
                if dict["feed"] != nil || dict["records"] != nil {
                    return .blueskyLikesJSON
                }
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

    fileprivate static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw) {
            return date
        }
        return try? Date.ISO8601FormatStyle().parse(raw)
    }
}

/// Parses Chrome, Safari, and Firefox Netscape Bookmark HTML exports.
public enum NetscapeBookmarkParser: Sendable {
    public static func parse(_ data: Data, defaultDate: Date = Date()) throws -> [ImportedEntry] {
        guard let html = String(data: data, encoding: .utf8) else {
            throw ArchiveImportError.invalidEncoding
        }
        let anchorPattern = #"<a\b([^>]*)>(.*?)</a>"#
        guard let anchorRegex = try? NSRegularExpression(
            pattern: anchorPattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return []
        }

        let nsHTML = html as NSString
        let matches = anchorRegex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        var entries: [ImportedEntry] = []
        for match in matches {
            guard match.numberOfRanges >= 3 else { continue }
            let attrs = nsHTML.substring(with: match.range(at: 1))
            let rawTitle = nsHTML.substring(with: match.range(at: 2))
            guard let rawHref = attributeValue("href", in: attrs),
                  let url = URL(string: unescapeHTML(rawHref)),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else { continue }

            let captureDate: Date
            if let rawAddDate = attributeValue("add_date", in: attrs),
               let seconds = Double(rawAddDate)
            {
                captureDate = Date(timeIntervalSince1970: seconds)
            } else {
                captureDate = defaultDate
            }

            let cleanedTitle = unescapeHTML(rawTitle)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            entries.append(ImportedEntry(
                externalReaction: nil,
                subjectKey: nil,
                url: url,
                title: cleanedTitle.isEmpty ? nil : cleanedTitle,
                text: nil,
                captureDate: captureDate,
                sourceName: "bookmarks"
            ))
        }
        return entries
    }

    private static func attributeValue(_ name: String, in attributes: String) -> String? {
        let pattern = #"\b\#(name)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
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

    static func unescapeHTML(_ text: String) -> String {
        var output = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
        if let numericRegex = try? NSRegularExpression(pattern: #"&#(x?[0-9a-fA-F]+);"#) {
            let matches = numericRegex.matches(in: output, range: NSRange(location: 0, length: (output as NSString).length))
            for match in matches.reversed() {
                let ns = output as NSString
                let body = ns.substring(with: match.range(at: 1))
                let codePoint: UInt32? = if body.lowercased().hasPrefix("x") {
                    UInt32(body.dropFirst(), radix: 16)
                } else {
                    UInt32(body, radix: 10)
                }
                if let codePoint, let scalar = UnicodeScalar(codePoint) {
                    output = ns.replacingCharacters(in: match.range, with: String(scalar))
                }
            }
        }
        return output
    }
}

/// Parses X's offline `like.js` export (`window.YTD.like.partN = [...]`) or raw JSON array.
public enum XLikeArchiveParser: Sendable {
    public static func parse(_ data: Data, defaultDate: Date = Date()) throws -> [ImportedEntry] {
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
        guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)),
              let array = object as? [[String: Any]]
        else {
            throw ArchiveImportError.malformedArchive("Expected X likes JSON array.")
        }

        var entries: [ImportedEntry] = []
        for element in array {
            let payload = (element["like"] as? [String: Any]) ?? element
            guard let tweetID = (payload["tweetId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !tweetID.isEmpty
            else { continue }
            let expandedString = (payload["expandedUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let url = expandedString.flatMap(URL.init(string:))
                ?? URL(string: "https://x.com/i/web/status/\(tweetID)")!
            let fullText = (payload["fullText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let firstLine = fullText?
                .split(whereSeparator: \.isNewline)
                .first
                .map(String.init)

            entries.append(ImportedEntry(
                externalReaction: .likeOnX,
                subjectKey: tweetID,
                url: url,
                title: (firstLine?.isEmpty == false) ? String(firstLine!.prefix(80)) : "X post \(tweetID)",
                text: (fullText?.isEmpty == false) ? fullText : nil,
                captureDate: defaultDate,
                sourceName: "x-like.js"
            ))
        }
        return entries
    }
}

/// Parses GitHub Stars REST JSON arrays (either standard repos or `application/vnd.github.star+json`).
public enum GitHubStarsParser: Sendable {
    public static func parse(_ data: Data, defaultDate: Date = Date()) throws -> [ImportedEntry] {
        guard let _ = String(data: data, encoding: .utf8) else {
            throw ArchiveImportError.invalidEncoding
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let array = object as? [[String: Any]]
        else {
            throw ArchiveImportError.malformedArchive("Expected GitHub stars JSON array.")
        }

        var entries: [ImportedEntry] = []
        for element in array {
            let repo = (element["repo"] as? [String: Any]) ?? element
            guard let fullName = (repo["full_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !fullName.isEmpty,
                  let htmlURLString = repo["html_url"] as? String,
                  let url = URL(string: htmlURLString)
            else { continue }
            let starredAt = ArchiveImporter.parseISO8601(element["starred_at"] as? String)
                ?? ArchiveImporter.parseISO8601(repo["created_at"] as? String)
                ?? defaultDate
            let description = (repo["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (description?.isEmpty == false) ? "\(fullName) — \(description!)" : fullName

            entries.append(ImportedEntry(
                externalReaction: .starOnGitHub,
                subjectKey: fullName,
                url: url,
                title: title,
                text: nil,
                captureDate: starredAt,
                sourceName: "github-stars"
            ))
        }
        return entries
    }
}

/// Parses Bluesky `app.bsky.feed.getActorLikes` or `com.atproto.repo.listRecords` JSON exports.
public enum BlueskyLikesParser: Sendable {
    public static func parse(_ data: Data, defaultDate: Date = Date()) throws -> [ImportedEntry] {
        guard let _ = String(data: data, encoding: .utf8) else {
            throw ArchiveImportError.invalidEncoding
        }
        guard let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ArchiveImportError.malformedArchive("Expected Bluesky likes JSON object.")
        }

        var entries: [ImportedEntry] = []
        if let feed = dict["feed"] as? [[String: Any]] {
            for item in feed {
                guard let post = item["post"] as? [String: Any],
                      let uri = post["uri"] as? String,
                      let parsedURI = parseAtURI(uri)
                else { continue }
                let author = post["author"] as? [String: Any]
                let handleOrDID = (author?["handle"] as? String) ?? (author?["did"] as? String) ?? parsedURI.repo
                let record = post["record"] as? [String: Any]
                let text = (record?["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let createdAt = ArchiveImporter.parseISO8601(record?["createdAt"] as? String) ?? defaultDate
                let subjectKey = "\(handleOrDID)/\(parsedURI.rkey)"
                let postURL = URL(string: "https://bsky.app/profile/\(handleOrDID)/post/\(parsedURI.rkey)")!
                let authorPrefix = (author?["handle"] as? String).map { "@\($0)" } ?? "Bluesky post"
                let snippet = text?.split(whereSeparator: \.isNewline).first.map { "\(authorPrefix): \($0)" } ?? authorPrefix

                entries.append(ImportedEntry(
                    externalReaction: .likeOnBluesky,
                    subjectKey: subjectKey,
                    url: postURL,
                    title: String(snippet.prefix(80)),
                    text: (text?.isEmpty == false) ? text : nil,
                    captureDate: createdAt,
                    sourceName: "bluesky-likes"
                ))
            }
            return entries
        }

        if let records = dict["records"] as? [[String: Any]] {
            for record in records {
                let value = record["value"] as? [String: Any]
                let subject = value?["subject"] as? [String: Any]
                guard let subjectURI = subject?["uri"] as? String,
                      let parsed = parseAtURI(subjectURI)
                else { continue }
                let createdAt = ArchiveImporter.parseISO8601(value?["createdAt"] as? String) ?? defaultDate
                let subjectKey = "\(parsed.repo)/\(parsed.rkey)"
                let postURL = URL(string: "https://bsky.app/profile/\(parsed.repo)/post/\(parsed.rkey)")!
                entries.append(ImportedEntry(
                    externalReaction: .likeOnBluesky,
                    subjectKey: subjectKey,
                    url: postURL,
                    title: "Bluesky post \(parsed.rkey)",
                    text: nil,
                    captureDate: createdAt,
                    sourceName: "bluesky-likes"
                ))
            }
            return entries
        }

        throw ArchiveImportError.malformedArchive("Missing feed or records array in Bluesky JSON.")
    }

    private static func parseAtURI(_ uri: String) -> (repo: String, rkey: String)? {
        guard uri.hasPrefix("at://") else { return nil }
        let parts = uri.dropFirst("at://".count).split(separator: "/").map(String.init)
        guard parts.count >= 3 else { return nil }
        return (parts[0], parts[2])
    }
}
