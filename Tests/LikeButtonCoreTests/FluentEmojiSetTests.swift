import Foundation
import Testing
@testable import LikeButtonCore

/// The pictures of Fluent UI Emoji that come with the application, and the set of
/// every icon a reaction may be drawn as.
@Suite struct FluentEmojiSetTests {
    @Test func thePicturesComeWithTheirLicenceAndTheCommitTheyWereTakenAt() throws {
        #expect(FluentEmojiSet.catalog.count == 43)
        #expect(FluentEmojiSet.side == 32)
        #expect(FluentEmojiSet.commit.wholeMatch(of: /[0-9a-f]{40}/) != nil)
        let directory = try #require(FluentEmojiSet.directory)
        let licence = try String(contentsOf: directory.appending(path: "LICENSE"), encoding: .utf8)
        #expect(licence.contains("MIT License"))
        #expect(licence.contains("Copyright (c) Microsoft Corporation"))
    }

    @Test func everyPictureHasANameOfItsOwnThatNoTablerIconHas() {
        let names = FluentEmojiSet.catalog.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(Set(FluentEmojiSet.catalog.map(\.emoji)).count == names.count)
        for icon in FluentEmojiSet.catalog {
            #expect(icon.name.hasPrefix(FluentEmojiSet.namePrefix), "\(icon.name)")
            #expect(TablerIconSet.byName[icon.name] == nil, "\(icon.name)")
            #expect(FluentEmojiSet.byName[icon.name] == icon)
            #expect(FluentEmojiSet.byEmoji[icon.emoji] == icon)
            #expect(!icon.emoji.unicodeScalars.contains("\u{FE0F}"), "\(icon.name)")
        }
        #expect(!TablerIconSet.catalog.contains { $0.name.hasPrefix(FluentEmojiSet.namePrefix) })
    }

    @Test func everyShapeIsAnOutlineWithinThePicturesSquare() throws {
        for icon in FluentEmojiSet.catalog {
            #expect(!icon.shapes.isEmpty, "\(icon.name)")
            for shape in icon.shapes {
                let segments = try #require(shape.segments, "\(icon.name)")
                guard case .move = segments.first else {
                    Issue.record("\(icon.name) has a shape that does not begin with a move")
                    continue
                }
                #expect(segments.contains(.close), "\(icon.name)")
                var coordinates: [Double] = []
                for segment in segments {
                    switch segment {
                    case .move(let x, let y), .line(let x, let y): coordinates += [x, y]
                    case .curve(let firstX, let firstY, let secondX, let secondY, let x, let y):
                        coordinates += [firstX, firstY, secondX, secondY, x, y]
                    case .close: break
                    }
                }
                #expect(coordinates.allSatisfy { $0 > -1 && $0 < FluentEmojiSet.side + 1 }, "\(icon.name)")
            }
        }
    }

    @Test func pathDataThatIsNotWrittenAsTheImportWritesItIsNotRead() {
        func segments(_ data: String) -> [FluentEmojiIcon.Segment]? {
            FluentEmojiIcon.Shape(isEvenOdd: false, pathData: data).segments
        }
        #expect(segments("M 1 2 L 3 4.5 C 1 1 2 2 3 3 Z") == [
            .move(x: 1, y: 2), .line(x: 3, y: 4.5),
            .curve(firstControlX: 1, firstControlY: 1, secondControlX: 2, secondControlY: 2, x: 3, y: 3), .close,
        ])
        #expect(segments("") == [])
        for data in ["M 1", "M 1 2 H 3", "m 1 2", "M 1 2 L x 4", "M 1 2 C 1 1 2 2 3", "1 2", "M1 2"] {
            #expect(segments(data) == nil, "\(data)")
        }
    }

    @Test func aPictureIsWrittenAsADocumentWithAMarginAndAPathToEachShape() throws {
        let fox = try #require(FluentEmojiSet.byName["fluent-fox"])
        let svg = try #require(FluentEmojiSet.svg(named: "fluent-fox", fill: "#ff9500"))
        // The square of 32 units with half a unit left clear on every side, drawn 24 wide.
        #expect(svg.hasPrefix(##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="-0.50 -0.50 33 33" width="24" height="24"><path fill="#ff9500" fill-rule="nonzero" d="M "##))
        #expect(svg.hasSuffix("</svg>"))
        #expect(svg.components(separatedBy: "<path ").count - 1 == fox.shapes.count)
        #expect(fox.shapes.count == 3)
        // The panda is one shape, filled by the even-odd rule.
        let panda = try #require(FluentEmojiSet.svg(named: "fluent-panda", fill: "#8e8e93", side: 48))
        #expect(panda.contains(#"width="48" height="48""#))
        #expect(panda.contains(#"fill-rule="evenodd""#))
        #expect(FluentEmojiSet.svg(named: "fox", fill: "#000000") == nil)
        #expect(FluentEmojiSet.svg(named: "fluent-zebra", fill: "#000000") == nil)
    }

    @Test func anIconOfEitherSetIsFoundAndDrawnByItsName() throws {
        #expect(ReactionIconSet.contains("heart"))
        #expect(ReactionIconSet.contains("fluent-fox"))
        #expect(!ReactionIconSet.contains("no-such-icon"))
        #expect(ReactionIconSet.svg(named: "heart", fill: "#ff3b30") == TablerIconSet.svg(named: "heart", fill: "#ff3b30"))
        #expect(ReactionIconSet.svg(named: "fluent-fox", fill: "#ff9500") == FluentEmojiSet.svg(named: "fluent-fox", fill: "#ff9500"))
        #expect(ReactionIconSet.svg(named: "no-such-icon", fill: "#000000") == nil)

        // A search looks through both, Tabler's first.
        #expect(ReactionIconSet.search("fox").map(\.name) == TablerIconSet.search("fox").map(\.name) + ["fluent-fox"])
        #expect(ReactionIconSet.search("").count == TablerIconSet.catalog.count + FluentEmojiSet.catalog.count)
        #expect(ReactionIconSet.search("fluent").count == FluentEmojiSet.catalog.count)
        // What is offered before any search begins with the icon a reaction has, of either set.
        #expect(ReactionIconSet.suggested(first: "fluent-fox").first?.name == "fluent-fox")
        #expect(ReactionIconSet.suggested(first: "heart").first?.name == "heart")
        #expect(ReactionIconSet.suggested().map(\.name) == TablerIconSet.suggested().map(\.name))
    }

    @Test func everyAnimalOfTheRegistryIsDrawnAsThePictureOfItsOwnEmoji() throws {
        let animals = ReactionRegistry.entries.filter { $0.meaning == .animal }
        #expect(animals.count == 45)
        // The spider and the deer keep Tabler's icons: their pictures are not plain fills.
        let tabler = animals.filter { TablerIconSet.byName[$0.reaction.icon.name] != nil }
        #expect(tabler.map(\.id) == ["spider", "deer"])
        for entry in animals where !tabler.contains(entry) {
            let picture = try #require(FluentEmojiSet.byName[entry.reaction.icon.name], "\(entry.id)")
            #expect(picture.name == FluentEmojiSet.namePrefix + entry.id.rawValue)
            #expect(picture.emoji == entry.reaction.emoji?.replacingOccurrences(of: "\u{FE0F}", with: ""), "\(entry.id)")
        }
        #expect(Set(animals.map(\.reaction.icon.name)).count == animals.count)
    }

    @Test func aReactionMadeByHandWithAnAnimalsEmojiIsSuggestedItsPicture() {
        #expect(ReactionIcon.suggestion(emoji: "🦊", title: "Foxes") == ReactionIcon(name: "fluent-fox", tint: .orange))
        #expect(ReactionIcon.suggestion(emoji: "🐱", title: "Kittens") == ReactionIcon(name: "fluent-cat", tint: .brown))
        #expect(ReactionIcon.suggestion(emoji: "❤️", title: "Adore") == ReactionIcon(name: "heart", tint: .red))
        #expect(ReactionIcon.suggestion(emoji: "🤔", title: "Thoughts") == ReactionIcon(name: "brain", tint: .purple))
        #expect(ReactionIcon.suggestion(emoji: "🦓", title: "Zebra") == ReactionIcon(name: "mood-smile", tint: .blue))
    }
}
