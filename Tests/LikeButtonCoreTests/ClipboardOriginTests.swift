import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct ClipboardOriginTests {
    private let safari = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
    private let chrome = SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome")
    private let notes = SourceApplication(identifier: "com.apple.Notes", name: "Notes")
    private let page = URL(string: "https://example.com/essay")!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func pageCopy(after seconds: TimeInterval, in application: SourceApplication? = nil) -> PageCopy {
        PageCopy(pageURL: page, pageTitle: "An Essay", date: start.addingTimeInterval(seconds), application: application)
    }

    // MARK: The note

    @Test func whatWasOnTheClipboardWhenNotingBeganHasNoOrigin() {
        let note = ClipboardOriginNote(changeCount: 7)
        #expect(note.origin(ofChangeCount: 7) == nil)
    }

    @Test func aChangeIsNotedWithTheApplicationInFrontAndANewOneReplacesIt() {
        var note = ClipboardOriginNote(changeCount: 7)
        note.noteChange(to: 8, application: notes, date: start)
        #expect(note.origin(ofChangeCount: 8) == ClipboardOrigin(application: notes))
        #expect(note.origin(ofChangeCount: 7) == nil)

        note.noteChange(to: 9, application: safari, date: start.addingTimeInterval(60))
        #expect(note.origin(ofChangeCount: 9) == ClipboardOrigin(application: safari))
        #expect(note.origin(ofChangeCount: 8) == nil, "only the clipboard as it is now has an origin on record")
    }

    @Test func aChangeAlreadyNotedKeepsTheApplicationItWasNotedWith() {
        var note = ClipboardOriginNote(changeCount: 7)
        note.noteChange(to: 8, application: notes, date: start)
        note.noteChange(to: 8, application: safari, date: start.addingTimeInterval(5))
        #expect(note.origin(ofChangeCount: 8) == ClipboardOrigin(application: notes))
    }

    @Test func aCopyReportedByABrowserGivesTheChangeItsPage() {
        var note = ClipboardOriginNote(changeCount: 7)
        note.noteChange(to: 8, application: chrome, date: start.addingTimeInterval(0.4))
        note.notePageCopy(pageCopy(after: 0, in: chrome))
        #expect(note.origin(ofChangeCount: 8) == ClipboardOrigin(application: chrome, pageURL: page, pageTitle: "An Essay"))
    }

    @Test func aCopyReportedBeforeItsChangeIsSeenWaitsForIt() {
        var note = ClipboardOriginNote(changeCount: 7)
        note.notePageCopy(pageCopy(after: 0, in: chrome))
        #expect(note.origin(ofChangeCount: 7) == nil)
        note.noteChange(to: 8, application: chrome, date: start.addingTimeInterval(0.9))
        #expect(note.origin(ofChangeCount: 8)?.pageURL == page)

        // It was taken for that change, and is not taken for the next as well.
        note.noteChange(to: 9, application: chrome, date: start.addingTimeInterval(1.5))
        #expect(note.origin(ofChangeCount: 9) == ClipboardOrigin(application: chrome))
    }

    @Test func aCopyMadeAtAnotherTimeThanTheChangeIsNotTakenForIt() {
        var note = ClipboardOriginNote(changeCount: 7)
        note.noteChange(to: 8, application: chrome, date: start)
        note.notePageCopy(pageCopy(after: -ClipboardOriginNote.longestDelayOfChange - 1, in: chrome))
        #expect(note.origin(ofChangeCount: 8) == ClipboardOrigin(application: chrome), "a copy long before the change")
        note.notePageCopy(pageCopy(after: ClipboardOriginNote.clockAllowance + 1, in: chrome))
        #expect(note.origin(ofChangeCount: 8) == ClipboardOrigin(application: chrome), "a copy after the change was seen")
    }

    @Test func aCopyInOneApplicationIsNotTakenForAChangeMadeInAnother() {
        var note = ClipboardOriginNote(changeCount: 7)
        // Copied on a page, then at once in Notes, and the browser's word came last.
        note.noteChange(to: 8, application: notes, date: start.addingTimeInterval(1))
        note.notePageCopy(pageCopy(after: 0, in: chrome))
        #expect(note.origin(ofChangeCount: 8) == ClipboardOrigin(application: notes))
    }

    @Test func aCopyIsTakenForAChangeWhoseApplicationIsNotKnownAndNamesItsBrowser() {
        var note = ClipboardOriginNote(changeCount: 7)
        note.noteChange(to: 8, application: nil, date: start.addingTimeInterval(0.2))
        note.notePageCopy(pageCopy(after: 0, in: safari))
        #expect(note.origin(ofChangeCount: 8) == ClipboardOrigin(application: safari, pageURL: page, pageTitle: "An Essay"))

        note.noteChange(to: 9, application: chrome, date: start.addingTimeInterval(10.2))
        note.notePageCopy(pageCopy(after: 10))
        #expect(note.origin(ofChangeCount: 9)?.application == chrome, "a report that names no browser leaves the one noted")
        #expect(note.origin(ofChangeCount: 9)?.pageURL == page)
    }

    // MARK: A copy as a request reports it

    @Test func aRequestReportsACopyByItsPageAndItsTime() throws {
        let request = BrowserRequest(
            action: .noteCopy, pageURL: "https://example.com/essay", pageTitle: "  An Essay ", time: 1_800_000_000_250
        )
        let copy = PageCopy(pageURL: page, pageTitle: "An Essay", date: start.addingTimeInterval(0.25))
        #expect(try BrowserCapturePlanner.validate(request, reactions: []) == .noteCopy(copy))

        let decoded = try JSONDecoder().decode(BrowserRequest.self, from: Data(
            #"{"version":1,"action":"note-copy","pageURL":"https://example.com/essay","pageTitle":"An Essay","time":1800000000250}"#.utf8
        ))
        #expect(try BrowserCapturePlanner.pageCopy(in: decoded) == copy)
    }

    @Test func aCopyOnNoWebPageOrAtNoTimeIsRefused() {
        for address in [nil, "", "file:///etc/passwd", "chrome://settings", "javascript:alert(1)"] {
            let request = BrowserRequest(action: .noteCopy, pageURL: address, time: 1_800_000_000_000)
            #expect(throws: BrowserRequestError.unsupportedAddress, "\(address ?? "nil")") {
                try BrowserCapturePlanner.pageCopy(in: request)
            }
        }
        for time in [nil, 0, -5, Double.infinity, Double.nan] {
            let request = BrowserRequest(action: .noteCopy, pageURL: "https://example.com/", time: time)
            #expect(throws: BrowserRequestError.missingTime) { try BrowserCapturePlanner.pageCopy(in: request) }
        }
    }

    @Test func aRequestToTurnTheNoteOnOrOffSaysWhich() throws {
        let on = BrowserRequest(action: .setNotingClipboardOrigin, noting: true)
        #expect(try BrowserCapturePlanner.validate(on, reactions: []) == .setNotingClipboardOrigin(true))
        let decoded = try JSONDecoder().decode(
            BrowserRequest.self, from: Data(#"{"version":1,"action":"set-noting-clipboard-origin","noting":false}"#.utf8)
        )
        #expect(try BrowserCapturePlanner.validate(decoded, reactions: []) == .setNotingClipboardOrigin(false))
        #expect(throws: BrowserRequestError.missingNoting) {
            try BrowserCapturePlanner.validate(BrowserRequest(action: .setNotingClipboardOrigin), reactions: [])
        }
    }

    // MARK: A capture with its origin

    @Test func copiedTextIsGivenItsPageAndTheAddressOfItsPassage() {
        let origin = ClipboardOrigin(application: chrome, pageURL: page, pageTitle: "An Essay")
        let capture = origin.applied(to: Capture(content: .text("a short passage")))
        #expect(capture.pageURL == page)
        #expect(capture.pageTitle == "An Essay")
        #expect(capture.sourceURL?.absoluteString == "https://example.com/essay#:~:text=a%20short%20passage")
    }

    @Test func aCaptureThatNamesItsOwnPageOrAddressKeepsThem() {
        let origin = ClipboardOrigin(application: chrome, pageURL: page, pageTitle: "An Essay")
        let other = URL(string: "https://other.example/")!
        let withPage = Capture(content: .text("words"), pageURL: other, pageTitle: "Other")
        #expect(origin.applied(to: withPage) == withPage)

        let image = Capture(content: .image(Data([1]), typeIdentifier: "public.png"), sourceURL: other)
        let applied = origin.applied(to: image)
        #expect(applied.sourceURL == other)
        #expect(applied.pageURL == page)
    }

    @Test func anOriginWithNoPageLeavesACaptureAsItIs() {
        let capture = Capture(content: .text("words"))
        #expect(ClipboardOrigin(application: notes).applied(to: capture) == capture)
    }

    @Test func thePagesOwnAddressCopiedIsNotSaidToBeOnThatPage() {
        let origin = ClipboardOrigin(application: chrome, pageURL: page, pageTitle: "An Essay")
        let capture = origin.applied(to: Capture(content: .link(page)))
        #expect(capture.pageURL == nil)
        #expect(capture.title == "An Essay")

        let link = URL(string: "https://example.com/another")!
        #expect(origin.applied(to: Capture(content: .link(link))).pageURL == page)
    }

    // MARK: The address of a passage

    @Test func aShortPassageIsNamedWholeAndALongerOneByItsEnds() {
        #expect(PassageAddress.address(of: "  one two\u{A0}three ", on: page)?.absoluteString
            == "https://example.com/essay#:~:text=one%20two%20three")
        #expect(PassageAddress.address(of: "one two three four five six seven eight nine ten", on: page)?.absoluteString
            == "https://example.com/essay#:~:text=one%20two%20three%20four,seven%20eight%20nine%20ten")
        // Paragraphs: the first words of the first and the last words of the last.
        #expect(PassageAddress.address(of: "First paragraph here.\n\nAnd the very last one ends.\n", on: page)?.absoluteString
            == "https://example.com/essay#:~:text=First%20paragraph%20here.,very%20last%20one%20ends.")
    }

    @Test func theEndsOfALongerPassageAreEachTakenFromOneBlock() {
        // A table's cells come apart by tabs, and a browser finds no words across two.
        #expect(PassageAddress.address(of: "First cell here\tSecond cell\nThird cell\tThe last cell", on: page)?.absoluteString
            == "https://example.com/essay#:~:text=First%20cell%20here,The%20last%20cell")
    }

    @Test func aFirstBlockOfAWordOrTwoIsGivenAsWhatStandsBeforeThePassage() {
        #expect(PassageAddress.address(of: "Use\n\nBurn only the refined oil supplied.\nMeasure it weekly.", on: page)?.absoluteString
            == "https://example.com/essay#:~:text=Use-,Burn%20only%20the%20refined,Measure%20it%20weekly.")
        #expect(PassageAddress.address(of: "Month\tGallons burned", on: page)?.absoluteString
            == "https://example.com/essay#:~:text=Month-,Gallons%20burned")
        #expect(PassageAddress.address(of: "Apples\nPears\nPlums", on: page)?.absoluteString
            == "https://example.com/essay#:~:text=Apples-,Pears,Plums")
        // Alone, it is all there is to name.
        #expect(PassageAddress.address(of: "Use", on: page)?.absoluteString == "https://example.com/essay#:~:text=Use")
    }

    /// The passages `PageTests/passage.test.js` copies in a browser, and opens the
    /// addresses of: what is made here of each text is what the browser is seen to go to.
    @Test func eachPassageABrowserIsSeenToGoToHasTheAddressMadeHere() throws {
        struct Passage: Decodable {
            var name: String
            var text: String
            var fragment: String
        }
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("PageTests/passages/passages.json")
        let passages = try JSONDecoder().decode([Passage].self, from: Data(contentsOf: file))
        #expect(passages.count >= 13)
        let essay = URL(string: "https://example.com/essay.html")!
        for passage in passages {
            #expect(
                PassageAddress.address(of: passage.text, on: essay)?.absoluteString == "https://example.com/essay.html#\(passage.fragment)",
                "\(passage.name)"
            )
        }
    }

    @Test func whatPartsTheTermsOfAFragmentIsEncodedInAWord() {
        #expect(PassageAddress.address(of: "well-known, R&D — naïve", on: page)?.absoluteString
            == "https://example.com/essay#:~:text=well%2Dknown%2C%20R%26D%20%E2%80%94%20na%C3%AFve")
    }

    @Test func aFragmentThePageHasIsKeptWithoutAnyPassageItNamed() {
        let section = URL(string: "https://example.com/essay?page=2#section-3")!
        #expect(PassageAddress.address(of: "some words", on: section)?.absoluteString
            == "https://example.com/essay?page=2#section-3:~:text=some%20words")
        let earlier = URL(string: "https://example.com/essay#section-3:~:text=old%20words")!
        #expect(PassageAddress.address(of: "some words", on: earlier)?.absoluteString
            == "https://example.com/essay#section-3:~:text=some%20words")
    }

    @Test func nothingIsMadeOfNoWordsOrOfWhatIsNotAWebPageOrOfAWordTooLongForAnAddress() {
        #expect(PassageAddress.address(of: " \n\t ", on: page) == nil)
        #expect(PassageAddress.address(of: "words", on: URL(fileURLWithPath: "/tmp/page.html")) == nil)
        #expect(PassageAddress.address(of: String(repeating: "x", count: 5_000), on: page) == nil)
    }
}
