// SPDX-License-Identifier: MIT

import Foundation

/// Synthesizes deterministic weekly or monthly local Markdown digests atop `SessionClustering`,
/// `ReactionRateTally`, and `StoreSnapshot` with zero external calls or credential leaks.
public enum ArchiveDigestGenerator: Sendable {
    /// Generates a structured report and clean Markdown synthesis for `period` ending at `now`.
    public static func generate(
        period: DigestPeriod,
        snapshot: StoreSnapshot,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        reactionRates: ReactionRateTally = ReactionRateTally(),
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ArchiveDigestReport {
        let endDay = CalendarDay(now, calendar: calendar)
        let startDay = endDay.adding(days: -(period.dayCount - 1))
        let startDate = calendar.date(
            from: DateComponents(year: startDay.year, month: startDay.month, day: startDay.day)
        ) ?? now.addingTimeInterval(-TimeInterval(period.dayCount) * 86_400)
        let endDate = now

        let reactionsByID = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let filedRecordIDs = snapshot.filedRecordIDs
        let listed = filedRecordIDs.isEmpty ? snapshot.items : snapshot.items.filter { !filedRecordIDs.contains($0.id) }
        let windowItems = listed
            .filter { $0.captureDate >= startDate && $0.captureDate <= endDate }
            .sorted { ($0.captureDate, $0.id) > ($1.captureDate, $1.id) }

        let total = windowItems.count
        let sessionByID = SessionClustering.sessions(ofSortedNewestFirst: windowItems)

        // Group items by session interval.
        var itemsBySession: [DateInterval: [Item]] = [:]
        for item in windowItems {
            let interval = sessionByID[item.id] ?? DateInterval(start: item.captureDate, duration: 0)
            itemsBySession[interval, default: []].append(item)
        }
        let sessionCount = itemsBySession.count
        let longestSessionItemCount = itemsBySession.values.map(\.count).max() ?? 0

        // Compute top reactions, sites, and kinds.
        var reactionCounts: [ReactionID: Int] = [:]
        var siteCounts: [String: Int] = [:]
        var kindCounts: [ItemKind: Int] = [:]
        for item in windowItems {
            reactionCounts[item.reactionIdentifier, default: 0] += 1
            if let site = item.site?.trimmingCharacters(in: .whitespacesAndNewlines), !site.isEmpty {
                siteCounts[site, default: 0] += 1
            }
            kindCounts[ItemKind(of: item), default: 0] += 1
        }

        let denom = Double(max(1, total))
        let topReactions = reactionCounts.map { id, count -> DigestBucket in
            let reaction = reactionsByID[id]
            let label: String
            if let emoji = reaction?.emoji, !emoji.isEmpty, let title = reaction?.title {
                label = "\(emoji) \(title)"
            } else {
                label = reaction?.title ?? id.rawValue
            }
            return DigestBucket(id: id.rawValue, label: label, count: count, share: Double(count) / denom)
        }.sorted { lhs, rhs in
            lhs.count != rhs.count ? lhs.count > rhs.count : lhs.label < rhs.label
        }

        let topSites = siteCounts.map { site, count in
            DigestBucket(id: site, label: site, count: count, share: Double(count) / denom)
        }.sorted { lhs, rhs in
            lhs.count != rhs.count ? lhs.count > rhs.count : lhs.label < rhs.label
        }

        let topKinds = kindCounts.map { kind, count in
            DigestBucket(id: kind.name, label: kind.name.capitalized, count: count, share: Double(count) / denom)
        }.sorted { lhs, rhs in
            lhs.count != rhs.count ? lhs.count > rhs.count : lhs.label < rhs.label
        }

        // Synthesize taste selectivity rates from ReactionRateTally.
        let rateSummaries = reactionRates.summary(from: startDay, through: endDay)
        let tasteRates: [SiteTasteRate] = rateSummaries.map { siteRate in
            let givenTotal = siteRate.given.values.reduce(0, +)
            let selectivity = siteRate.seen > 0 ? Double(givenTotal) / Double(siteRate.seen) : 0
            return SiteTasteRate(
                siteName: siteRate.site.name,
                postsSeen: siteRate.seen,
                reactionsGiven: givenTotal,
                selectivityRate: selectivity
            )
        }

        // Notable sittings (densest sittings, breaking ties by newest startDate).
        let notableSittings: [DigestSittingSummary] = itemsBySession
            .sorted { lhs, rhs in
                if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
                return lhs.key.start > rhs.key.start
            }
            .prefix(5)
            .map { interval, items in
                var sReactions: [ReactionID: Int] = [:]
                var sSites: [String: Int] = [:]
                for item in items {
                    sReactions[item.reactionIdentifier, default: 0] += 1
                    if let site = item.site, !site.isEmpty { sSites[site, default: 0] += 1 }
                }
                let reactionNames = sReactions
                    .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.rawValue < $1.key.rawValue }
                    .prefix(3)
                    .map { reactionsByID[$0.key]?.title ?? $0.key.rawValue }
                let siteNames = sSites
                    .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                    .prefix(3)
                    .map(\.key)
                let sampleTitles = items.prefix(3).map(Self.safeTitle(for:))
                return DigestSittingSummary(
                    id: "\(Int64(interval.start.timeIntervalSince1970))-\(items.count)",
                    startDate: interval.start,
                    endDate: interval.end,
                    itemCount: items.count,
                    topReactions: reactionNames,
                    topSites: siteNames,
                    sampleTitles: sampleTitles
                )
            }

        // Highlights (rich items across distinct sites/reactions).
        let bulkTexts = enrichment.bulkTexts(for: windowItems.map(\.id))
        let scoredHighlights: [(item: Item, score: Double, reason: String)] = windowItems.map { item in
            var score = 1.0
            var reasons: [String] = []
            if item.provenance.method == .offlineSnapshot {
                score += 4.0
                reasons.append("Offline snapshot")
            }
            if let product = item.provenance.product, !product.isEmpty {
                score += 3.0
                if let price = product.price {
                    reasons.append("Product (\(price))")
                } else {
                    reasons.append("Product")
                }
            }
            if let texts = bulkTexts[item.id] {
                if let link = texts.linkText, link.count >= 200 {
                    score += 2.5
                    reasons.append("Readable page")
                }
                if let transcript = texts.transcriptText, transcript.count >= 80 {
                    score += 2.5
                    reasons.append("Transcript")
                }
                if let ocr = texts.ocrText, ocr.count >= 40 {
                    score += 1.5
                    reasons.append("OCR text")
                }
            }
            if let title = item.provenance.title, !title.isEmpty {
                score += 1.0
            }
            let reason = reasons.isEmpty ? ItemKind(of: item).name.capitalized : reasons.prefix(2).joined(separator: " · ")
            return (item, score, reason)
        }.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return (lhs.item.captureDate, lhs.item.id) > (rhs.item.captureDate, rhs.item.id)
        }

        var selectedHighlights: [DigestHighlight] = []
        var siteUsage: [String: Int] = [:]
        for candidate in scoredHighlights {
            if selectedHighlights.count >= 10 { break }
            let siteKey = candidate.item.site ?? ""
            if !siteKey.isEmpty, siteUsage[siteKey, default: 0] >= 3 {
                continue
            }
            siteUsage[siteKey, default: 0] += 1
            let reactionTitle = reactionsByID[candidate.item.reactionIdentifier]?.title ?? candidate.item.reactionIdentifier.rawValue
            selectedHighlights.append(
                DigestHighlight(
                    itemID: candidate.item.id,
                    title: Self.safeTitle(for: candidate.item),
                    reactionTitle: reactionTitle,
                    captureDate: candidate.item.captureDate,
                    site: candidate.item.site,
                    safeURL: SessionDigestFormatter.safeOutboundURL(for: candidate.item),
                    reason: candidate.reason
                )
            )
        }

        let markdown = renderMarkdown(
            period: period,
            startDay: startDay,
            endDay: endDay,
            totalItems: total,
            sessionCount: sessionCount,
            longestSessionItemCount: longestSessionItemCount,
            topReactions: Array(topReactions.prefix(8)),
            topSites: Array(topSites.prefix(8)),
            topKinds: topKinds,
            tasteRates: tasteRates,
            notableSittings: notableSittings,
            highlights: selectedHighlights
        )

        return ArchiveDigestReport(
            period: period,
            startDate: startDate,
            endDate: endDate,
            totalItems: total,
            sessionCount: sessionCount,
            longestSessionItemCount: longestSessionItemCount,
            topReactions: Array(topReactions.prefix(8)),
            topSites: Array(topSites.prefix(8)),
            topKinds: topKinds,
            tasteRates: tasteRates,
            notableSittings: notableSittings,
            highlights: selectedHighlights,
            markdown: markdown
        )
    }

    private static func safeTitle(for item: Item) -> String {
        let raw: String
        if let title = item.provenance.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            raw = title
        } else if let pageTitle = item.provenance.pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !pageTitle.isEmpty {
            raw = pageTitle
        } else {
            switch item.payload {
            case .text(let text):
                raw = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Saved note"
            case .image(let fileName), .file(let fileName):
                raw = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
            case .link(let url):
                raw = url.host(percentEncoded: false) ?? "Saved link"
            }
        }
        let collapsed = raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        let neutralized = SessionDigestFormatter.neutralizeDiscordMentions(in: collapsed)
        if neutralized.count > 120 {
            return String(neutralized.prefix(119)) + "…"
        }
        return neutralized.isEmpty ? "Saved item" : neutralized
    }

    private static func renderMarkdown(
        period: DigestPeriod,
        startDay: CalendarDay,
        endDay: CalendarDay,
        totalItems: Int,
        sessionCount: Int,
        longestSessionItemCount: Int,
        topReactions: [DigestBucket],
        topSites: [DigestBucket],
        topKinds: [DigestBucket],
        tasteRates: [SiteTasteRate],
        notableSittings: [DigestSittingSummary],
        highlights: [DigestHighlight]
    ) -> String {
        let titleWord = period == .weekly ? "Weekly" : "Monthly"
        var lines: [String] = [
            "# \(titleWord) Archive Digest (\(startDay.description) – \(endDay.description))",
            "",
            "- **Saved items:** \(totalItems)",
            "- **Saving sittings:** \(sessionCount) (longest sitting: \(longestSessionItemCount) \(longestSessionItemCount == 1 ? "item" : "items"))",
        ]

        if !topReactions.isEmpty {
            lines.append("")
            lines.append("## Top Reactions")
            for bucket in topReactions {
                let pct = Int((bucket.share * 100).rounded())
                lines.append("- **\(bucket.label):** \(bucket.count) (\(pct)%)")
            }
        }

        if !topSites.isEmpty {
            lines.append("")
            lines.append("## Top Sources")
            for bucket in topSites {
                let pct = Int((bucket.share * 100).rounded())
                lines.append("- **\(bucket.label):** \(bucket.count) (\(pct)%)")
            }
        }

        if !topKinds.isEmpty {
            lines.append("")
            lines.append("## Content Mix")
            let mix = topKinds.map { "\($0.label): \($0.count)" }.joined(separator: " · ")
            lines.append(mix)
        }

        if !tasteRates.isEmpty {
            lines.append("")
            lines.append("## Taste & Selectivity Rates")
            for rate in tasteRates {
                let pct = String(format: "%.1f%%", rate.selectivityRate * 100)
                lines.append("- **\(rate.siteName):** \(rate.reactionsGiven) reactions across \(rate.postsSeen) posts seen (\(pct) selectivity)")
            }
        }

        if !notableSittings.isEmpty {
            lines.append("")
            lines.append("## Notable Sittings")
            let dateFormat = Date.ISO8601FormatStyle(timeZone: TimeZone(secondsFromGMT: 0) ?? .gmt)
                .year().month().day()
                .dateTimeSeparator(.standard)
                .time(includingFractionalSeconds: false)
            for sitting in notableSittings {
                let dateLabel = sitting.startDate.formatted(dateFormat)
                let context = (sitting.topReactions + sitting.topSites).prefix(4).joined(separator: ", ")
                let contextSuffix = context.isEmpty ? "" : " — \(context)"
                lines.append("- **\(dateLabel)** (\(sitting.itemCount) \(sitting.itemCount == 1 ? "item" : "items"))\(contextSuffix)")
                for sample in sitting.sampleTitles.prefix(2) {
                    lines.append("  - \(sample)")
                }
            }
        }

        if !highlights.isEmpty {
            lines.append("")
            lines.append("## Highlights")
            for highlight in highlights {
                let urlSuffix = highlight.safeURL.map { " — <\($0.absoluteString)>" } ?? ""
                lines.append("- **\(highlight.title)** (`\(highlight.reactionTitle)`, \(highlight.reason))\(urlSuffix)")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }
}

/// Builds a deterministic, day-seeded high-signal **Rediscover** deck of forgotten saves from
/// prior months without ever reading or materializing cloud-evicted (`SF_DATALESS`) files.
public enum RediscoverQueueBuilder: Sendable {
    public static let defaultMinimumAgeDays = 30
    public static let defaultLimit = 25

    public static func build(
        snapshot: StoreSnapshot,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        minimumAgeDays: Int = defaultMinimumAgeDays,
        limit: Int = defaultLimit,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [RediscoverEntry] {
        let clampedMinAge = max(1, minimumAgeDays)
        let clampedLimit = max(1, min(limit, 100))
        let cutoff = now.addingTimeInterval(-TimeInterval(clampedMinAge) * 86_400)
        let filedRecordIDs = snapshot.filedRecordIDs
        let listed = filedRecordIDs.isEmpty ? snapshot.items : snapshot.items.filter { !filedRecordIDs.contains($0.id) }

        let candidates = listed.filter { $0.captureDate <= cutoff }
        guard !candidates.isEmpty else { return [] }

        let bulkTexts = enrichment.bulkTexts(for: candidates.map(\.id))
        let daySeed = CalendarDay(now, calendar: calendar).description

        // Score candidates by milestone resonance, content richness, local availability, and daily rotation jitter.
        let scored: [(item: Item, ageDays: Int, score: Double, reason: String)] = candidates.map { item in
            let ageDays = max(1, Int(now.timeIntervalSince(item.captureDate) / 86_400))
            var score = 1.0
            var badges: [String] = []

            // Anniversary / milestone resonance (around 1m, 3m, 6m, 12m, 24m).
            for milestone in [30, 90, 180, 365, 730] {
                if abs(ageDays - milestone) <= 7 {
                    score += 3.0
                    break
                }
            }

            if item.provenance.method == .offlineSnapshot {
                score += 4.0
                badges.append("Offline snapshot")
            }
            if let product = item.provenance.product, !product.isEmpty {
                score += 2.5
                badges.append("Product")
            }
            if let texts = bulkTexts[item.id] {
                if let link = texts.linkText, link.count >= 250 {
                    score += 2.5
                    badges.append("Readable article")
                }
                if let transcript = texts.transcriptText, transcript.count >= 100 {
                    score += 2.5
                    badges.append("Transcript")
                }
                if let ocr = texts.ocrText, ocr.count >= 40 {
                    score += 1.5
                    badges.append("Indexed text")
                }
            }
            if case .text(let preview) = item.payload, preview.count >= 120 {
                score += 1.5
                if !badges.contains("Offline snapshot") { badges.append("Long note") }
            }
            if let title = item.provenance.title, !title.isEmpty {
                score += 0.75
            }
            if snapshot.datalessItems.contains(item.id) {
                score -= 2.0
            }

            // Deterministic gentle daily rotation (0.0 ..< 1.5) keyed by daySeed + item.id.
            let jitter = Self.deterministicUnitHash(seed: daySeed, value: item.id.rawValue) * 1.5
            score += jitter

            let ageLabel = Self.ageDescription(days: ageDays)
            let reason = badges.isEmpty
                ? "Saved \(ageLabel)"
                : "Saved \(ageLabel) · \(badges.prefix(2).joined(separator: " · "))"
            return (item, ageDays, score, reason)
        }.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.id.rawValue < rhs.item.id.rawValue
        }

        // Greedy diversity pass so the deck spans multiple reactions and sites.
        // Because `scored` is descending and penalties are non-negative, we can stop scanning
        // once `candidate.score <= bestAdjusted`.
        var selected: [RediscoverEntry] = []
        selected.reserveCapacity(min(clampedLimit, scored.count))
        var picked = [Bool](repeating: false, count: scored.count)
        var usedBySite: [String: Int] = [:]
        var usedByReaction: [ReactionID: Int] = [:]

        while selected.count < clampedLimit {
            var bestIndex = -1
            var bestAdjusted = -Double.infinity
            for index in scored.indices {
                if picked[index] { continue }
                let candidate = scored[index]
                if candidate.score <= bestAdjusted { break }
                let sitePenalty = Double(usedBySite[candidate.item.site ?? "", default: 0]) * 1.4
                let reactionPenalty = Double(usedByReaction[candidate.item.reactionIdentifier, default: 0]) * 0.8
                let adjusted = candidate.score - sitePenalty - reactionPenalty
                if adjusted > bestAdjusted {
                    bestAdjusted = adjusted
                    bestIndex = index
                }
            }
            guard bestIndex >= 0 else { break }
            picked[bestIndex] = true
            let pick = scored[bestIndex]
            if let site = pick.item.site, !site.isEmpty {
                usedBySite[site, default: 0] += 1
            }
            usedByReaction[pick.item.reactionIdentifier, default: 0] += 1
            selected.append(
                RediscoverEntry(
                    itemID: pick.item.id,
                    ageDays: pick.ageDays,
                    score: pick.score,
                    reason: pick.reason
                )
            )
        }

        return selected
    }

    private static func ageDescription(days: Int) -> String {
        if days >= 365 {
            let years = max(1, Int((Double(days) / 365.0).rounded()))
            return years == 1 ? "1 year ago" : "\(years) years ago"
        }
        if days >= 60 {
            let months = max(2, Int((Double(days) / 30.0).rounded()))
            return "\(months) months ago"
        }
        if days >= 28 {
            return "1 month ago"
        }
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }

    private static func deterministicUnitHash(seed: String, value: String) -> Double {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in seed.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        hash ^= 0xFF
        for byte in value.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return Double(hash & 0xFFFF_FFFF) / Double(UInt32.max)
    }
}
