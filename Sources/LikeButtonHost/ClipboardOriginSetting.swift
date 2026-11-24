import Foundation
import LikeButtonCore

/// Whether the application notes where the clipboard's contents came from, where that
/// is kept.
///
/// As with the record of external reactions (see `RecordingSetting`), the setting is
/// the application's and the extension keeps none of its own: the host reads it for
/// each request, refuses word of a copy while it is off, says how it stands in every
/// reply, and sets it when the switch in the browser asks. A host with no application
/// beside it has no such setting: nothing there notes where the clipboard came from.
package struct ClipboardOriginSetting: Sendable {
    /// Whether the origin is noted: not, until the person turns it on.
    package var isNoting: @Sendable () -> Bool
    /// Keeps whether the origin is noted, in place of what stood.
    package var setNoting: @Sendable (Bool) throws -> Void

    package init(isNoting: @escaping @Sendable () -> Bool, setNoting: @escaping @Sendable (Bool) throws -> Void) {
        self.isNoting = isNoting
        self.setNoting = setNoting
    }

    /// The setting kept in `settings.json` (see `HostSettingsStore`).
    package static func file(_ file: URL, onChange: @escaping @Sendable () -> Void = {}) -> ClipboardOriginSetting {
        HostSettingsStore(file: file).clipboardOriginSetting(onChange: onChange)
    }
}

extension PageCopy {
    /// The copy as a notification to another process carries it: as a request reports
    /// one, with the browser it was made in.
    package var userInfo: [String: String] {
        var userInfo = ["page": pageURL.absoluteString, "time": String(date.timeIntervalSince1970 * 1000)]
        if let pageTitle { userInfo["title"] = pageTitle }
        if let identifier = application?.identifier { userInfo["applicationIdentifier"] = identifier }
        if let name = application?.name { userInfo["applicationName"] = name }
        return userInfo
    }

    /// The copy a notification carries, or nil for one that names no page with a web
    /// address or no time. Any process may post a notification, so it is read as a
    /// request is.
    package init?(userInfo: [AnyHashable: Any]?) {
        let request = BrowserRequest(
            action: .noteCopy,
            pageURL: userInfo?["page"] as? String,
            pageTitle: userInfo?["title"] as? String,
            time: (userInfo?["time"] as? String).flatMap(Double.init)
        )
        guard let copy = try? BrowserCapturePlanner.pageCopy(in: request) else { return nil }
        self = copy
        let identifier = userInfo?["applicationIdentifier"] as? String
        let name = userInfo?["applicationName"] as? String
        if identifier != nil || name != nil { application = SourceApplication(identifier: identifier, name: name) }
    }
}
