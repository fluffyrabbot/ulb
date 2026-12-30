// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonHost
import Observation

/// Parsed Sparkle feed and public key configuration from the bundle metadata.
public struct UpdateConfiguration: Equatable, Sendable {
    public let feedURL: URL?
    public let publicEDKey: String?
    public let currentVersion: String
    public let currentBuild: String

    public var isConfigured: Bool {
        feedURL != nil && publicEDKey != nil
    }

    /// Returns a valid HTTPS feed URL with a non-empty host, or `nil` when unset or unexpanded.
    public static func validFeedURL(from raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.contains("$("), trimmed.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              let host = url.host,
              !host.isEmpty
        else { return nil }
        return url
    }

    /// Returns a base64-encoded 32-byte Ed25519 public key, or `nil` when unset or invalid.
    public static func validPublicEDKey(from raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.contains("$("),
              let data = Data(base64Encoded: trimmed),
              data.count == 32
        else { return nil }
        return trimmed
    }

    public init(bundle: Bundle = .main) {
        let rawFeedURL = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String
        let rawPublicKey = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        self.init(
            feedURL: Self.validFeedURL(from: rawFeedURL),
            publicEDKey: Self.validPublicEDKey(from: rawPublicKey),
            currentVersion: AboutPanel.versionString(bundle: bundle),
            currentBuild: AboutPanel.buildString(bundle: bundle)
        )
    }

    package init(
        feedURL: URL?,
        publicEDKey: String?,
        currentVersion: String = BuildVersion.fallback,
        currentBuild: String = "1"
    ) {
        self.feedURL = Self.validFeedURL(from: feedURL?.absoluteString)
        self.publicEDKey = Self.validPublicEDKey(from: publicEDKey)
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
    }
}

/// Abstracts the underlying updater implementation (Sparkle in the app target) so tests
/// can exercise updater state and gentle reminders without linking Sparkle into SwiftPM.
@MainActor
public protocol UpdateDriver: AnyObject {
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var pendingUpdateVersion: String? { get }
    var onStateChange: (() -> Void)? { get set }
    func start() throws
    func checkForUpdates()
}

/// Coordinates app update checks, automatic-check preference, and menu-bar gentle reminders.
@MainActor
@Observable
public final class UpdateController {
    public let configuration: UpdateConfiguration
    private let driver: (any UpdateDriver)?

    public private(set) var isStarted = false
    public private(set) var startErrorMessage: String?
    public private(set) var canCheckForUpdates = false
    public private(set) var pendingUpdateVersion: String?
    private var storedAutomaticallyChecks = false

    public var onReminderChange: (() -> Void)?

    public var isConfigured: Bool {
        configuration.isConfigured && driver != nil
    }

    public var automaticallyChecksForUpdates: Bool {
        get { isConfigured && isStarted ? storedAutomaticallyChecks : false }
        set {
            guard isConfigured, isStarted, let driver else { return }
            driver.automaticallyChecksForUpdates = newValue
            syncFromDriver()
        }
    }

    public var menuItemTitle: String {
        pendingUpdateVersion.map { String(localized: "Update Available (\($0))…", bundle: .module) } ?? String(localized: "Check for Updates…", bundle: .module)
    }

    public var statusItemToolTip: String {
        pendingUpdateVersion.map { String(localized: "Universal Like Button — Update Available (\($0))", bundle: .module) } ?? "Universal Like Button"
    }

    public var settingsRowTitle: String {
        pendingUpdateVersion != nil ? String(localized: "Update available", bundle: .module) : String(localized: "Check for updates", bundle: .module)
    }

    public var settingsActionTitle: String {
        pendingUpdateVersion != nil ? String(localized: "Install Update…", bundle: .module) : String(localized: "Check Now", bundle: .module)
    }

    public var statusNote: String {
        if let startErrorMessage {
            return String(localized: "Updater could not start: \(startErrorMessage)", bundle: .module)
        }
        if !isConfigured {
            return String(localized: "Not configured in this build.", bundle: .module)
        }
        if let version = pendingUpdateVersion {
            return String(localized: "Version \(version) is ready to install.", bundle: .module)
        }
        return String(localized: "Version \(configuration.currentVersion) (\(configuration.currentBuild))", bundle: .module)
    }

    public init(configuration: UpdateConfiguration = UpdateConfiguration(), driver: (any UpdateDriver)? = nil) {
        self.configuration = configuration
        self.driver = driver
        driver?.onStateChange = { [weak self] in
            self?.syncFromDriver()
        }
    }

    public func startIfConfigured() {
        guard isConfigured, !isStarted, let driver else { return }
        do {
            try driver.start()
            isStarted = true
            startErrorMessage = nil
            syncFromDriver()
        } catch {
            startErrorMessage = error.localizedDescription
            canCheckForUpdates = false
        }
    }

    public func checkForUpdates() {
        guard canCheckForUpdates, let driver else { return }
        driver.checkForUpdates()
    }

    public func syncFromDriver() {
        canCheckForUpdates = isStarted && (driver?.canCheckForUpdates ?? false)
        storedAutomaticallyChecks = driver?.automaticallyChecksForUpdates ?? false
        let nextPending = driver?.pendingUpdateVersion
        if nextPending != pendingUpdateVersion {
            pendingUpdateVersion = nextPending
            onReminderChange?()
        }
    }
}
