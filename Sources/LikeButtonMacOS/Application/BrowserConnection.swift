// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import Observation
import SafariServices

/// Both windows use the full status read from the manifests. A working host
/// registration alone says nothing about whether an extension is installed.
extension BrowserIntegration.RegistrationStatus {
    enum Action {
        case register, useThisCopy, retry

        var title: String {
            switch self {
            case .register: String(localized: "Register", bundle: .module)
            case .useThisCopy: String(localized: "Use This Copy", bundle: .module)
            case .retry: String(localized: "Retry", bundle: .module)
            }
        }
    }

    var action: Action? {
        switch self {
        case .noBrowserFound, .registered: nil
        case .notRegistered, .partiallyRegistered: .register
        case .registeredElsewhere(_, _, let missing): missing ? .retry : .useThisCopy
        case .outdatedOrigins: .retry
        }
    }

    var canUnregister: Bool {
        switch self {
        case .registered, .partiallyRegistered: true
        default: false
        }
    }

    var message: String {
        switch self {
        case .registered(let names):
            String(localized: "This app is registered with \(names.formatted(.list(type: .and))).", bundle: .module)
        case .partiallyRegistered(let registered, let unregistered):
            String(localized: "Registered with \(registered.formatted(.list(type: .and))). Still needed for \(unregistered.formatted(.list(type: .and))).", bundle: .module)
        case .notRegistered(let names):
            String(localized: "Register this app to let the extension save from \(names.formatted(.list(type: .and))).", bundle: .module)
        case .noBrowserFound:
            String(localized: "No supported Chromium browser profile found.", bundle: .module)
        case .registeredElsewhere(let names, _, let missing):
            missing
                ? String(localized: "The app registered with \(names.formatted(.list(type: .and))) is missing. Retry to repair its registration.", bundle: .module)
                : String(localized: "Another copy is registered with \(names.formatted(.list(type: .and))). Switching will direct browser saves to this app.", bundle: .module)
        case .outdatedOrigins(let names):
            String(localized: "Update this app’s registration for \(names.formatted(.list(type: .and))) to allow the current extension.", bundle: .module)
        }
    }

    var otherPaths: [String] {
        if case .registeredElsewhere(_, let paths, _) = self { return paths }
        return []
    }
}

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
    /// Allow a little more than the minute between extension requests.
    static let connectedInterval: TimeInterval = 150

    /// Set only after verifying a signed-out install. The host must still
    /// recognize both identifiers while the public listing is unavailable.
    static let storeListingAddress: URL? = nil
    static let safariExtensionBundleIdentifier = "com.memorysynchub.universal-like-button.safari-extension"
    static let safariInstructions = String(localized: "Keep this app open. In Safari → Settings → Extensions, enable Universal Like Button and allow the sites you choose.", bundle: .module)
    static let safariSettingsFallbackMessage = String(localized: "Couldn’t open Safari Settings automatically. Open Safari → Settings → Extensions and enable Universal Like Button.", bundle: .module)

    @ObservationIgnored let settings: HostSettingsStore
    @ObservationIgnored private let register: () throws -> BrowserIntegration.Installation
    @ObservationIgnored private let repair: (Set<String>) throws -> BrowserIntegration.Installation?
    @ObservationIgnored private let unregister: () throws -> BrowserIntegration.Installation
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let desktop: Desktop
    @ObservationIgnored private let openSafariPreferences: @MainActor @Sendable (String, @escaping @Sendable (Error?) -> Void) -> Void
    @ObservationIgnored private let registrationStatus: (() -> BrowserIntegration.RegistrationStatus)?
    @ObservationIgnored private var visibleObservers = 0
    @ObservationIgnored private nonisolated(unsafe) var expiryTask: Task<Void, Never>?
    private var contactRevision: UInt64 = 0

    private(set) var registration: BrowserIntegration.RegistrationStatus?
    private(set) var registrationError: String?
    private(set) var safariSettingsError: String?
    private(set) var contacts: [BrowserContact] = []

    var connectedContacts: [BrowserContact] {
        _ = contactRevision
        let current = now()
        return contacts.filter { current.timeIntervalSince($0.date) < Self.connectedInterval }
    }

    init(
        settings: HostSettingsStore = .resolved(),
        registration: BrowserIntegration.RegistrationStatus? = nil,
        registrationStatus: (() -> BrowserIntegration.RegistrationStatus)? = nil,
        now: @escaping () -> Date = Date.init,
        desktop: Desktop = .live,
        openSafariPreferences: @escaping @MainActor @Sendable (String, @escaping @Sendable (Error?) -> Void) -> Void = { identifier, completion in
            SFSafariApplication.showPreferencesForExtension(withIdentifier: identifier, completionHandler: completion)
        },
        repair: @escaping (Set<String>) throws -> BrowserIntegration.Installation? = { _ in nil },
        unregister: @escaping () throws -> BrowserIntegration.Installation = { try BrowserIntegration.uninstall() },
        register: @escaping () throws -> BrowserIntegration.Installation
    ) {
        self.settings = settings
        self.registration = registration
        self.registrationStatus = registrationStatus
        self.now = now
        self.desktop = desktop
        self.openSafariPreferences = openSafariPreferences
        self.repair = repair
        self.unregister = unregister
        self.register = register
        contacts = Self.loadedContacts(from: settings)
    }

    deinit {
        expiryTask?.cancel()
    }

    func inspectRegistration() {
        if let registrationStatus {
            let current = registrationStatus()
            if registration != current {
                registration = current
                registrationError = nil
            }
        }
    }

    func beginObservingContacts() {
        visibleObservers += 1
        contactDidChangeElsewhere()
    }

    func endObservingContacts() {
        visibleObservers = max(0, visibleObservers - 1)
        if visibleObservers == 0 {
            expiryTask?.cancel()
            expiryTask = nil
        }
    }

    var nextContactExpiry: Date? {
        connectedContacts.map { $0.date.addingTimeInterval(Self.connectedInterval) }.min()
    }

    private func scheduleContactExpiry() {
        expiryTask?.cancel()
        expiryTask = nil
        guard visibleObservers > 0, let deadline = nextContactExpiry else { return }
        let delay = max(0, deadline.timeIntervalSince(now()))
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.contactRevision &+= 1
            self.scheduleContactExpiry()
        }
    }

    private static func loadedContacts(from settings: HostSettingsStore) -> [BrowserContact] {
        settings.browserContacts()
            .map { BrowserContact(date: $0.value, browserName: $0.key.isEmpty ? nil : $0.key) }
            .sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return ($0.browserName ?? "") < ($1.browserName ?? "")
            }
    }

    /// Re-read before writing. If another copy registered since the last
    /// render, show its path and require a new, explicit “Use This Copy” click.
    func registerWithBrowsers(for displayed: BrowserIntegration.RegistrationStatus) {
        inspectRegistration()
        guard registration == displayed, let action = displayed.action else { return }
        registrationError = nil
        do {
            switch action {
            case .retry:
                _ = try repair([])
            case .useThisCopy:
                _ = try repair(Set(displayed.otherPaths))
            case .register:
                let names = try register().browserNames
                registration = names.isEmpty ? .noBrowserFound : .registered(names)
            }
            inspectRegistration()
        } catch {
            inspectRegistration()
            registrationError = String(localized: "Couldn’t register this app. \(error.localizedDescription)", bundle: .module)
        }
    }

    func unregisterFromBrowsers(for displayed: BrowserIntegration.RegistrationStatus) {
        inspectRegistration()
        guard registration == displayed, displayed.canUnregister else { return }
        registrationError = nil
        do {
            let names = try unregister().browserNames
            registration = .notRegistered(names)
            inspectRegistration()
        } catch {
            inspectRegistration()
            registrationError = String(localized: "Couldn’t unregister this app. \(error.localizedDescription)", bundle: .module)
        }
    }

    /// Reads the browser contacts again, after the host wrote one.
    func contactDidChangeElsewhere() {
        contacts = Self.loadedContacts(from: settings)
        scheduleContactExpiry()
    }

    /// Recent contact can come from a different browser or copy using the same settings.
    var isConnected: Bool {
        !connectedContacts.isEmpty
    }

    /// What is said of the extension's connection.
    var connectionMessage: String {
        guard let latest = contacts.first else { return String(localized: "No extension has contacted the app yet.", bundle: .module) }
        let active = connectedContacts
        if !active.isEmpty {
            let names = active.map { $0.browserName ?? String(localized: "a browser", bundle: .module, comment: "Stands in a sentence for the name of a browser") }
            return String(localized: "Recent extension contact from \(names.formatted(.list(type: .and))).", bundle: .module)
        }
        let browser = latest.browserName ?? String(localized: "a browser", bundle: .module)
        let when = latest.date.formatted(.relative(presentation: .named))
        return String(localized: "An extension last contacted the app from \(browser) \(when).", bundle: .module)
    }

    /// What is said of getting the extension.
    var installationMessage: String {
        if Self.storeListingAddress != nil {
            return String(localized: "Add the extension to your browser from the Chrome Web Store. It works in Google Chrome, Brave, Chromium and Microsoft Edge.", bundle: .module)
        }
        return String(localized: "The Chrome Web Store listing is unavailable. You can save locally or use Safari.", bundle: .module)
    }

    func openStoreListing() {
        guard let address = Self.storeListingAddress else { return }
        desktop.openURL(address)
    }

    func openSafariSettings() {
        safariSettingsError = nil
        openSafariPreferences(Self.safariExtensionBundleIdentifier) { [weak self] error in
            guard error != nil else { return }
            deliverToMainActor {
                self?.safariSettingsError = Self.safariSettingsFallbackMessage
            }
        }
    }
}
