// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct MediaTranscriptionTests {
    @Test func audioFormatAndTranscriptCueFormatting() throws {
        #expect(AudioFormat.isAudio(fileName: "voice-memo.m4a"))
        #expect(AudioFormat.isAudio(fileName: "podcast.MP3"))
        #expect(AudioFormat.isAudio(fileName: "recording.wav"))
        #expect(!AudioFormat.isAudio(fileName: "notes.txt"))
        #expect(AudioFormat.isTranscribableMedia(fileName: "demo.mp4"))
        #expect(AudioFormat.isTranscribableMedia(fileName: "clip.m4a"))
        #expect(!AudioFormat.isTranscribableMedia(fileName: "slide.png"))

        #expect(TranscriptCue.formatTimestamp(0) == "00:00")
        #expect(TranscriptCue.formatTimestamp(65.9) == "01:05")
        #expect(TranscriptCue.formatTimestamp(3723) == "1:02:03")
        #expect(TranscriptCue.formatTimestamp(-5) == "00:00")

        let cue = TranscriptCue(startSeconds: 125.4, endSeconds: 132.0, text: "  Distributed consensus  ", source: .speech)
        #expect(cue.formattedTimestamp == "02:05")
        #expect(cue.text == "Distributed consensus")
        let roundTripped = try JSONDecoder().decode(TranscriptCue.self, from: try JSONEncoder().encode(cue))
        #expect(roundTripped == cue)
    }

    @Test func youtubeURLParsingAndTimestampJumpLinks() throws {
        let variants = [
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ&feature=share",
            "https://m.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://music.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://youtu.be/dQw4w9WgXcQ?si=abc",
            "https://www.youtube.com/shorts/dQw4w9WgXcQ",
            "https://www.youtube.com/embed/dQw4w9WgXcQ",
            "https://www.youtube.com/live/dQw4w9WgXcQ",
        ]
        for raw in variants {
            let url = try #require(URL(string: raw))
            #expect(YouTubeURL.videoID(from: url) == "dQw4w9WgXcQ")
            let seek = try #require(YouTubeURL.timestampURL(for: url, seconds: 95.8))
            #expect(seek.absoluteString == "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=95s")
        }

        #expect(YouTubeURL.videoID(from: try #require(URL(string: "https://example.com/watch?v=dQw4w9WgXcQ"))) == nil)
        #expect(YouTubeURL.videoID(from: try #require(URL(string: "https://www.youtube.com/watch?v=short"))) == nil)
        #expect(YouTubeURL.videoID(from: try #require(URL(string: "https://www.youtube.com/@channel"))) == nil)
    }

    @Test func queryServiceMatchesTranscriptStageGeneratesSnippetAndRanksRelevance() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let ytItem = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://www.youtube.com/watch?v=abcdefghijk"))),
                title: "Systems Engineering Talk"
            ),
            reaction: like, method: .browserExtension, date: date
        )
        let plainNote = try temporary.store.save(
            Capture(content: .text("Grocery list")),
            reaction: like, method: .drop, date: date.addingTimeInterval(30)
        )

        struct StubTranscriptEnrichment: EnrichmentReading {
            let isMediaTranscriptionAvailable = true
            let transcripts: [ItemID: String]

            func ocrText(for itemID: ItemID) -> String? { nil }
            func transcriptText(for itemID: ItemID) -> String? { transcripts[itemID] }
            func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { [] }
            func matchingItemIDs(forWords words: [String], stage: IndexedTextStage) -> Set<ItemID> {
                guard stage == .transcript else { return [] }
                let folded = words.map { SearchTextFolding.fold($0) }.filter { !$0.isEmpty }
                return Set(transcripts.compactMap { id, text in
                    let f = SearchTextFolding.fold(text)
                    return folded.allSatisfy { f.contains($0) } ? id : nil
                })
            }
            func indexedItemIDs(for stage: IndexedTextStage) -> Set<ItemID> {
                stage == .transcript ? Set(transcripts.keys) : []
            }
        }

        let enrichment = StubTranscriptEnrichment(transcripts: [
            ytItem.id: "[01:20] Raft leader election prevents split-brain partitions.",
        ])
        let snapshot = temporary.store.snapshot()
        let service = QueryService(store: temporary.store, enrichment: enrichment)

        let result = service.execute(ItemQuery(words: ["split-brain"]), in: snapshot, ranking: .relevance)
        #expect(result.matches.count == 1)
        let match = try #require(result.matches.first)
        #expect(match.item.id == ytItem.id)
        #expect(match.matchedFields.contains(.transcript))
        #expect(match.snippets[.transcript]?.contains("split-brain") == true)
        #expect((match.relevanceScore ?? 0) > 0)

        // Filtering by IndexedTextStage.transcript isolates only transcribed items.
        let stageOnly = service.execute(ItemQuery(requiredEnrichmentStage: .transcript), in: snapshot)
        #expect(stageOnly.matches.map(\.item.id) == [ytItem.id])
        #expect(!stageOnly.matches.contains(where: { $0.item.id == plainNote.id }))
    }
}
