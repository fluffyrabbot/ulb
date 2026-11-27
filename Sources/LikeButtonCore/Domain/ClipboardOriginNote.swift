// SPDX-License-Identifier: MIT

import Foundation

/// A copy made on a page in a browser, as the browser extension reports it: where and
/// when, and never what was copied.
public struct PageCopy: Sendable, Equatable {
    public var pageURL: URL
    public var pageTitle: String?
    /// When the copy was made, on the person's own clock.
    public var date: Date
    /// The browser the page was open in.
    public var application: SourceApplication?

    public init(pageURL: URL, pageTitle: String? = nil, date: Date, application: SourceApplication? = nil) {
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.date = date
        self.application = application
    }
}

/// Where what is on the clipboard came from, as far as was noted when it was copied.
public struct ClipboardOrigin: Sendable, Equatable {
    /// The application that was in front when the clipboard changed, or the browser
    /// that reported the copy. Nil when neither is known, as for what was copied on
    /// another device.
    public var application: SourceApplication?
    /// The page the copy was made on, when a browser reported it.
    public var pageURL: URL?
    public var pageTitle: String?

    public init(application: SourceApplication? = nil, pageURL: URL? = nil, pageTitle: String? = nil) {
        self.application = application
        self.pageURL = pageURL
        self.pageTitle = pageTitle
    }

    /// A capture of the clipboard with the page it was copied on, where the capture
    /// names none of its own. Copied text is given the address of its passage on the
    /// page (see `PassageAddress`), which is made here, from the text being saved: the
    /// origin itself holds nothing of what was copied.
    public func applied(to capture: Capture) -> Capture {
        guard let pageURL, capture.pageURL == nil else { return capture }
        var capture = capture
        if case .link(pageURL) = capture.content {
            // The page's own address was copied: the page is the content, not where it was.
            capture.title = capture.title ?? pageTitle
            return capture
        }
        capture.pageURL = pageURL
        capture.pageTitle = capture.pageTitle ?? pageTitle
        if capture.sourceURL == nil, case .text(let text) = capture.content {
            capture.sourceURL = PassageAddress.address(of: text, on: pageURL)
        }
        return capture
    }
}

/// The note of where the clipboard's present contents came from.
///
/// It holds one origin, of the clipboard as it is now: a new copy replaces it, and
/// nothing of what was copied is ever in it. The clipboard's change count, which rises
/// whenever its contents are replaced, says which contents an origin is of. What was
/// on the clipboard when noting began has no origin on record.
public struct ClipboardOriginNote: Sendable, Equatable {
    /// The longest a change to the clipboard may be seen after a copy on a page and
    /// still be taken for that copy. A change is seen when the clipboard is next looked
    /// at, which is a moment after it was made.
    public static let longestDelayOfChange: TimeInterval = 2
    /// How far before a copy on a page a change may seem to have been seen and still be
    /// taken for it: the browser's clock and the application's are read apart.
    public static let clockAllowance: TimeInterval = 0.25

    /// The change count of the clipboard as last seen.
    public private(set) var changeCount: Int
    /// When the change to `changeCount` was seen, or nil for the clipboard as it stood
    /// when noting began.
    private var changeDate: Date?
    private var origin: ClipboardOrigin?
    /// The latest copy a browser reported that no change has yet been taken for.
    private var unmatchedPageCopy: PageCopy?

    /// A note that begins with the clipboard as it stands, of unknown origin.
    public init(changeCount: Int) {
        self.changeCount = changeCount
    }

    /// Notes that the clipboard's contents were replaced while `application` was in
    /// front. A change count already noted changes nothing.
    public mutating func noteChange(to changeCount: Int, application: SourceApplication?, date: Date) {
        guard changeCount != self.changeCount else { return }
        self.changeCount = changeCount
        changeDate = date
        origin = ClipboardOrigin(application: application)
        if let copy = unmatchedPageCopy { notePageCopy(copy) }
    }

    /// Notes a copy a browser reported. It is taken for the change last seen when the
    /// two were made at about the same time and, where the application of each is
    /// known, in the same one; otherwise it waits for the next change.
    public mutating func notePageCopy(_ copy: PageCopy) {
        guard isOfPresentChange(copy) else {
            unmatchedPageCopy = copy
            return
        }
        unmatchedPageCopy = nil
        origin = ClipboardOrigin(
            application: copy.application ?? origin?.application, pageURL: copy.pageURL, pageTitle: copy.pageTitle
        )
    }

    /// Where the clipboard's contents at a change count came from, or nil when they
    /// are not the contents the note is of, or their origin was never seen.
    public func origin(ofChangeCount changeCount: Int) -> ClipboardOrigin? {
        changeCount == self.changeCount ? origin : nil
    }

    private func isOfPresentChange(_ copy: PageCopy) -> Bool {
        guard let changeDate else { return false }
        let delay = changeDate.timeIntervalSince(copy.date)
        guard delay >= -Self.clockAllowance, delay <= Self.longestDelayOfChange else { return false }
        if let noted = origin?.application?.identifier, let reported = copy.application?.identifier {
            return noted == reported
        }
        return true
    }
}
