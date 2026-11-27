// SPDX-License-Identifier: MIT

import Foundation

/// Unified pointer capture bar configuration shared between the desktop application,
/// native messaging host (`settings.json`), and browser extension.
public struct CaptureBarConfiguration: Codable, Equatable, Sendable {
    /// Where the pointer capture bar is permitted to run.
    public enum SiteScope: String, Codable, CaseIterable, Hashable, Sendable {
        /// Runs on every http/https site once browser host permission is granted,
        /// excluding hosts denied by `hostRules` or `defaultExcludedHosts`.
        case allSites = "all-sites"
        /// Runs only on statically bundled site adapters without optional host permission.
        case integratedSitesOnly = "integrated-sites-only"
        /// Never opens the pointer capture bar; native context menus remain available.
        case disabled = "disabled"
    }

    /// High-level preset governing which target families open the pointer capture bar.
    public enum Availability: String, Codable, CaseIterable, Hashable, Sendable {
        /// Opens for every target family including bare page right-clicks.
        case everywhere = "everywhere"
        /// Opens for media, selections, posts/cards, links, and semantic blocks (not bare whitespace).
        case contentOnly = "content-only"
        /// Quiet mode: opens only for media, explicit selections, and links.
        case mediaAndSelections = "media-and-selections"
        /// Explicit subset stored in `enabledTargets`.
        case custom = "custom"
    }

    /// Human-meaningful categories of page targets that can trigger the pointer capture bar.
    public enum TargetFamily: String, Codable, CaseIterable, Hashable, Sendable {
        case media = "media"
        case selection = "selection"
        case postsAndCards = "posts-and-cards"
        case links = "links"
        case blocks = "blocks"
        case page = "page"
    }

    /// How holding Option/Alt during a right-click affects the pointer capture bar.
    public enum ModifierBehavior: String, Codable, CaseIterable, Hashable, Sendable {
        case suppressWithOption = "suppress-with-option"
        case requireOption = "require-option"
        case always = "always"
    }

    /// Explicit per-host override for whether the pointer capture bar opens on a hostname.
    public enum HostPolicy: String, Codable, CaseIterable, Hashable, Sendable {
        case excluded = "excluded"
        case included = "included"
    }

    /// Atomic per-host rule update carried in a configuration patch.
    public struct HostRuleUpdate: Codable, Equatable, Sendable {
        public var host: String
        public var policy: HostPolicy?

        public init(host: String, policy: HostPolicy?) {
            self.host = host
            self.policy = policy
        }
    }

    /// Strict partial update decoded from browser requests and applied atomically to stored settings.
    public struct Patch: Codable, Equatable, Sendable {
        public var siteScope: SiteScope?
        public var availability: Availability?
        public var enabledTargets: [TargetFamily]?
        public var orientation: Orientation?
        public var modifierBehavior: ModifierBehavior?
        public var hostRules: [String: HostPolicy]?
        public var hostRule: HostRuleUpdate?

        public init(
            siteScope: SiteScope? = nil,
            availability: Availability? = nil,
            enabledTargets: [TargetFamily]? = nil,
            orientation: Orientation? = nil,
            modifierBehavior: ModifierBehavior? = nil,
            hostRules: [String: HostPolicy]? = nil,
            hostRule: HostRuleUpdate? = nil
        ) {
            self.siteScope = siteScope
            self.availability = availability
            self.enabledTargets = enabledTargets
            self.orientation = orientation
            self.modifierBehavior = modifierBehavior
            self.hostRules = hostRules
            self.hostRule = hostRule
        }

        public var isEmpty: Bool {
            siteScope == nil
                && availability == nil
                && enabledTargets == nil
                && orientation == nil
                && modifierBehavior == nil
                && hostRules == nil
                && hostRule == nil
        }
    }

    /// Maximum explicit host overrides kept in `hostRules`.
    public static let maximumHostRuleCount = 500
    /// Maximum candidate chips offered in one pointer capture bar.
    public static let maximumCandidates = 4

    /// Web applications with canvas or rich-document right-click menus excluded by default.
    /// Users can re-enable any host with `hostRules[host] = .included`.
    public static let defaultExcludedHosts: [String] = [
        "canva.com",
        "docs.google.com",
        "excalidraw.com",
        "figma.com",
        "github.dev",
        "miro.com",
        "overleaf.com",
        "sheets.google.com",
        "slides.google.com",
        "vscode.dev",
        "www.canva.com",
        "www.figma.com",
        "www.overleaf.com",
    ]

    private static let defaultExcludedHostSet: Set<String> = Set(defaultExcludedHosts)

    public static let `default` = CaptureBarConfiguration()

    public var siteScope: SiteScope
    public var availability: Availability
    public var enabledTargets: [TargetFamily]
    public var orientation: Orientation
    public var modifierBehavior: ModifierBehavior
    public var hostRules: [String: HostPolicy]

    public init(
        siteScope: SiteScope = .allSites,
        availability: Availability = .everywhere,
        enabledTargets: [TargetFamily]? = nil,
        orientation: Orientation = .horizontal,
        modifierBehavior: ModifierBehavior = .suppressWithOption,
        hostRules: [String: HostPolicy] = [:]
    ) {
        self.siteScope = siteScope
        if let enabledTargets {
            let canonical = Self.canonicalTargets(enabledTargets)
            self.enabledTargets = canonical
            self.availability = availability == .custom ? .custom : Self.availability(for: canonical)
        } else {
            self.availability = availability
            self.enabledTargets = Self.targets(for: availability)
        }
        self.orientation = orientation
        self.modifierBehavior = modifierBehavior
        self.hostRules = Self.normalizeHostRules(hostRules)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedScope = (try? container.decodeIfPresent(String.self, forKey: .siteScope))
            .flatMap(SiteScope.init(rawValue:)) ?? .allSites
        let decodedAvailability = (try? container.decodeIfPresent(String.self, forKey: .availability))
            .flatMap(Availability.init(rawValue:))
        let decodedRawTargets = try? container.decodeIfPresent([String].self, forKey: .enabledTargets)
        let decodedTargets = decodedRawTargets.map { rawList in
            Self.canonicalTargets(rawList.compactMap(TargetFamily.init(rawValue:)))
        }
        let decodedOrientation = (try? container.decodeIfPresent(String.self, forKey: .orientation))
            .flatMap(Orientation.init(rawValue:)) ?? .horizontal
        let decodedModifier = (try? container.decodeIfPresent(String.self, forKey: .modifierBehavior))
            .flatMap(ModifierBehavior.init(rawValue:)) ?? .suppressWithOption
        let decodedRawHostRules = (try? container.decodeIfPresent([String: String].self, forKey: .hostRules)) ?? [:]
        var parsedHostRules: [String: HostPolicy] = [:]
        for (rawHost, rawPolicy) in decodedRawHostRules {
            if let policy = HostPolicy(rawValue: rawPolicy) {
                parsedHostRules[rawHost] = policy
            }
        }

        self.siteScope = decodedScope
        if let decodedTargets {
            self.enabledTargets = decodedTargets
            if let decodedAvailability, decodedAvailability == .custom {
                self.availability = .custom
            } else {
                self.availability = Self.availability(for: decodedTargets)
            }
        } else {
            let resolvedAvailability = decodedAvailability ?? .everywhere
            self.availability = resolvedAvailability
            self.enabledTargets = Self.targets(for: resolvedAvailability)
        }
        self.orientation = decodedOrientation
        self.modifierBehavior = decodedModifier
        self.hostRules = Self.normalizeHostRules(parsedHostRules)
    }

    /// Target families active for a named availability preset.
    public static func targets(for availability: Availability) -> [TargetFamily] {
        switch availability {
        case .everywhere:
            [.media, .selection, .postsAndCards, .links, .blocks, .page]
        case .contentOnly:
            [.media, .selection, .postsAndCards, .links, .blocks]
        case .mediaAndSelections:
            [.media, .selection, .links]
        case .custom:
            [.media, .selection, .postsAndCards, .links, .blocks, .page]
        }
    }

    /// Deduplicates and orders target families in canonical `TargetFamily.allCases` order.
    public static func canonicalTargets(_ targets: some Sequence<TargetFamily>) -> [TargetFamily] {
        let set = Set(targets)
        return TargetFamily.allCases.filter { set.contains($0) }
    }

    /// Maps a canonical target set back to its matching named preset, or `.custom`.
    public static func availability(for targets: [TargetFamily]) -> Availability {
        let canonical = canonicalTargets(targets)
        for preset in [Availability.everywhere, .contentOnly, .mediaAndSelections] {
            if canonical == Self.targets(for: preset) {
                return preset
            }
        }
        return .custom
    }

    /// Normalizes a raw hostname for rule storage and matching, or returns `nil` if invalid.
    public static func normalizeHost(_ raw: String) -> String? {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host.count <= 253, !host.hasPrefix("."), !host.contains("..") else { return nil }
        let isValid = host.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x61 && scalar.value <= 0x7A) // a-z
                || (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
                || scalar == "."
                || scalar == "-"
        }
        return isValid ? host : nil
    }

    /// Normalizes and bounds a host-rule map deterministically.
    public static func normalizeHostRules(_ raw: [String: HostPolicy]) -> [String: HostPolicy] {
        var normalized: [String: HostPolicy] = [:]
        for (rawHost, policy) in raw.sorted(by: { $0.key < $1.key }) {
            guard let host = normalizeHost(rawHost) else { continue }
            if normalized[host] == nil, normalized.count >= maximumHostRuleCount { break }
            normalized[host] = policy
        }
        return normalized
    }

    /// Whether the pointer capture bar is permitted on `host` after applying explicit overrides
    /// and built-in editor exclusions.
    public func isHostAllowed(_ host: String) -> Bool {
        guard siteScope != .disabled else { return false }
        guard let normalized = Self.normalizeHost(host) else { return false }
        if let override = hostRules[normalized] {
            return override == .included
        }
        return !Self.defaultExcludedHostSet.contains(normalized)
    }

    public func isTargetEnabled(_ target: TargetFamily) -> Bool {
        enabledTargets.contains(target)
    }

    /// Updates `availability` and synchronizes `enabledTargets` for named presets.
    public mutating func setAvailability(_ next: Availability) {
        availability = next
        if next != .custom {
            enabledTargets = Self.targets(for: next)
        }
    }

    /// Enables or disables one target family and recomputes `availability`.
    public mutating func setTarget(_ target: TargetFamily, enabled: Bool) {
        var set = Set(enabledTargets)
        if enabled {
            set.insert(target)
        } else {
            set.remove(target)
        }
        enabledTargets = Self.canonicalTargets(set)
        availability = Self.availability(for: enabledTargets)
    }

    /// Sets or removes a host override rule.
    @discardableResult
    public mutating func setHostPolicy(_ policy: HostPolicy?, for rawHost: String) -> Bool {
        guard let host = Self.normalizeHost(rawHost) else { return false }
        if let policy {
            if hostRules[host] == nil, hostRules.count >= Self.maximumHostRuleCount {
                return false
            }
            hostRules[host] = policy
        } else {
            hostRules.removeValue(forKey: host)
        }
        return true
    }

    /// Applies a validated partial update atomically.
    public mutating func apply(_ patch: Patch) {
        if let siteScope = patch.siteScope {
            self.siteScope = siteScope
        }
        if let enabledTargets = patch.enabledTargets {
            let canonical = Self.canonicalTargets(enabledTargets)
            self.enabledTargets = canonical
            if let availability = patch.availability, availability == .custom {
                self.availability = .custom
            } else {
                self.availability = Self.availability(for: canonical)
            }
        } else if let availability = patch.availability {
            setAvailability(availability)
        }
        if let orientation = patch.orientation {
            self.orientation = orientation
        }
        if let modifierBehavior = patch.modifierBehavior {
            self.modifierBehavior = modifierBehavior
        }
        if let hostRules = patch.hostRules {
            self.hostRules = Self.normalizeHostRules(hostRules)
        }
        if let hostRule = patch.hostRule {
            _ = setHostPolicy(hostRule.policy, for: hostRule.host)
        }
    }

    /// Applies profile defaults while preserving the user's own `hostRules`.
    public mutating func applyProfileDefaults(from profileConfiguration: CaptureBarConfiguration) {
        siteScope = profileConfiguration.siteScope
        availability = profileConfiguration.availability
        enabledTargets = profileConfiguration.enabledTargets
        orientation = profileConfiguration.orientation
        modifierBehavior = profileConfiguration.modifierBehavior
    }
}
