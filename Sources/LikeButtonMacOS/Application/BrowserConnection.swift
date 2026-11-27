// SPDX-License-Identifier: GPL-3.0-only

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

    @ObservationIgnored let settings: HostSettingsStore
    @ObservationIgnored private let register: () throws -> BrowserIntegration.Installation
    @ObservationIgnored private let unregister: () throws -> BrowserIntegration.Installation
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let desktop: Desktop
    /// What the latest registration came to; nil until one is made or read.
    var registration: BrowserRegistrationOutcome?
    private(set) var contacts: [BrowserContact] = []

    var contact: BrowserContact? { contacts.first }

    var connectedContacts: [BrowserContact] {
        let current = now()
        return contacts.filter { current.timeIntervalSince($0.date) < Self.connectedInterval }
    }

    init(
        settings: HostSettingsStore = .resolved(),
        registration: BrowserRegistrationOutcome? = nil,
        now: @escaping () -> Date = Date.init,
        desktop: Desktop = .live,
        unregister: @escaping () throws -> BrowserIntegration.Installation = { try BrowserIntegration.uninstall() },
        register: @escaping () throws -> BrowserIntegration.Installation
    ) {
        self.settings = settings
        self.registration = registration
        self.now = now
        self.desktop = desktop
        self.unregister = unregister
        self.register = register
        contacts = Self.loadedContacts(from: settings)
    }

    private static func loadedContacts(from settings: HostSettingsStore) -> [BrowserContact] {
        settings.browserContacts()
            .map { BrowserContact(date: $0.value, browserName: $0.key.isEmpty ? nil : $0.key) }
            .sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return ($0.browserName ?? "") < ($1.browserName ?? "")
            }
    }

    /// Registers the application with the browsers in use.
    func registerWithBrowsers() {
        registration = BrowserRegistrationOutcome(registering: register)
    }

    /// Removes the application's native messaging manifests from all browsers.
    func unregisterFromBrowsers() {
        registration = BrowserRegistrationOutcome(unregistering: unregister)
    }

    /// Reads the browser contacts again, after the host wrote one.
    func contactDidChangeElsewhere() {
        contacts = Self.loadedContacts(from: settings)
    }

    /// Whether at least one browser extension reached the application lately enough to be
    /// taken as connected now.
    var isConnected: Bool {
        !connectedContacts.isEmpty
    }

    /// What is said of the extension's connection.
    var connectionMessage: String {
        guard let latest = contacts.first else { return "The extension has not reached the application yet." }
        let active = connectedContacts
        if !active.isEmpty {
            let names = active.map { $0.browserName ?? "a browser" }
            return "The extension is connected in \(names.formatted(.list(type: .and)))."
        }
        let browser = latest.browserName ?? "a browser"
        let when = latest.date.formatted(.relative(presentation: .named))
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
        desktop.openURL(address)
    }
}
