import AppKit
import LikeButtonCore
import LikeButtonHost
import Observation

/// The last time a browser reached the application through its extension, and which.
struct BrowserContact: Equatable {
    var date: Date
    /// The browser's name, when the host could tell which started it.
    var browserName: String?
}

extension Preferences {
    static let lastBrowserContactDateKey = "LastBrowserContactDate"
    static let lastBrowserContactNameKey = "LastBrowserContactName"
    static let hasShownGettingStartedKey = "HasShownGettingStarted"

    /// The last time a browser reached the application, as the host keeps it; nil
    /// when none ever has.
    var lastBrowserContact: BrowserContact? {
        get {
            guard let date = defaults.object(forKey: Self.lastBrowserContactDateKey) as? Date else { return nil }
            return BrowserContact(date: date, browserName: defaults.string(forKey: Self.lastBrowserContactNameKey))
        }
        nonmutating set {
            defaults.set(newValue?.date, forKey: Self.lastBrowserContactDateKey)
            defaults.set(newValue?.browserName, forKey: Self.lastBrowserContactNameKey)
        }
    }

    /// Whether the Getting Started window has been shown, as it is at the first launch.
    var hasShownGettingStarted: Bool {
        get { defaults.bool(forKey: Self.hasShownGettingStartedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.hasShownGettingStartedKey) }
    }
}

extension BrowserContact {
    /// How often the host writes a contact down when the same browser keeps asking:
    /// the extension asks once a minute, and the application needs no finer word.
    static let recordingInterval: TimeInterval = 30

    /// What the host, run from the application's executable, does when a browser
    /// reaches it: keeps the contact in the application's preferences and tells a
    /// running application. A host whose settings the environment replaces, as the
    /// tests' is, leaves the person's preferences alone.
    static func recorder(
        defaults: @escaping @Sendable () -> UserDefaults = { .standard },
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: @escaping @Sendable () -> Date = Date.init,
        announce: @escaping @Sendable () -> Void = {
            DistributedNotificationCenter.default().postNotificationName(
                NativeMessagingHost.browserDidConnectNotification, object: nil, userInfo: nil, deliverImmediately: true
            )
        }
    ) -> @Sendable (SourceApplication?) -> Void {
        if let file = environment[RecordingSetting.environmentKey], !file.isEmpty { return { _ in } }
        return { browser in
            let preferences = Preferences(defaults: defaults())
            let contact = BrowserContact(date: now(), browserName: browser?.name)
            if let last = preferences.lastBrowserContact, last.browserName == contact.browserName,
               contact.date.timeIntervalSince(last.date) < recordingInterval {
                return
            }
            preferences.lastBrowserContact = contact
            preferences.defaults.synchronize()
            announce()
        }
    }
}

/// The connection to the browsers as the Getting Started window and the Browser pane
/// show it: the registration of the application with them, and whether the
/// extension has reached the application.
@MainActor
@Observable
final class BrowserConnection {
    /// How long after its last contact the extension is still taken to be connected:
    /// a little more than the minute between the extension's requests.
    static let connectedInterval: TimeInterval = 150

    /// The extension's page in the Chrome Web Store, once it has one; until then the
    /// extension is loaded unpacked from the source.
    static var storeListingAddress: URL? {
        BrowserIntegration.storeExtensionIdentifier.flatMap { URL(string: "https://chromewebstore.google.com/detail/\($0)") }
    }

    @ObservationIgnored let preferences: Preferences
    @ObservationIgnored private let register: () throws -> BrowserIntegration.Installation
    @ObservationIgnored private let now: () -> Date
    /// What the latest registration came to; nil until one is made or read.
    var registration: BrowserRegistrationOutcome?
    private(set) var contact: BrowserContact?

    init(
        preferences: Preferences,
        registration: BrowserRegistrationOutcome? = nil,
        now: @escaping () -> Date = Date.init,
        register: @escaping () throws -> BrowserIntegration.Installation
    ) {
        self.preferences = preferences
        self.registration = registration
        self.now = now
        self.register = register
        contact = preferences.lastBrowserContact
    }

    /// Registers the application with the browsers in use.
    func registerWithBrowsers() {
        registration = BrowserRegistrationOutcome(registering: register)
    }

    /// Reads the contact again, after the host wrote one.
    func contactDidChangeElsewhere() {
        preferences.defaults.synchronize()
        contact = preferences.lastBrowserContact
    }

    /// Whether the extension reached the application lately enough to be taken as
    /// connected now.
    var isConnected: Bool {
        guard let contact else { return false }
        return now().timeIntervalSince(contact.date) < Self.connectedInterval
    }

    /// What is said of the extension's connection.
    var connectionMessage: String {
        guard let contact else { return "The extension has not reached the application yet." }
        let browser = contact.browserName ?? "a browser"
        if isConnected { return "The extension is connected in \(browser)." }
        let when = contact.date.formatted(.relative(presentation: .named))
        return "The extension last reached the application from \(browser) \(when)."
    }

    /// What is said of getting the extension.
    var installationMessage: String {
        if Self.storeListingAddress != nil {
            return "Add the extension to your browser from the Chrome Web Store. It works in Google Chrome, Brave, Chromium and Microsoft Edge."
        }
        return "Open the browser’s extensions page, turn on Developer mode, choose Load unpacked and select the BrowserExtension folder of the source."
    }

    func openStoreListing() {
        guard let address = Self.storeListingAddress else { return }
        NSWorkspace.shared.open(address)
    }
}
