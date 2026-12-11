// SPDX-License-Identifier: MIT

import PermissionGuide

/// A permission held in System Settings that a private build asks for in Getting Started,
/// for a capability of its own: what it is for, the list in System Settings that holds it,
/// where it stands, and how macOS is first asked for it.
///
/// Getting Started shows it while `isOffered` answers true. While it has never been asked
/// for, a button asks with `request`; once it is refused, the guide leads to its list in
/// System Settings and stands down the moment it is granted.
public struct SettingsPermission: Sendable {
    /// Where a permission stands, as the system says at this moment.
    public enum Standing: Equatable, Sendable {
        case granted
        /// Never asked for: `request` asks with the system's own prompt.
        case unrequested
        /// Asked for and refused: only System Settings grants it now.
        case refused
        /// Withheld on this Mac by a configuration profile or Screen Time, which the
        /// person cannot change.
        case restricted
    }

    /// Names the permission among those Getting Started shows.
    public let id: String
    /// The title of its step in Getting Started.
    public let title: String
    /// What the permission is for, read before macOS asks.
    public let purpose: String
    /// The title of the button that asks for it.
    public let requestTitle: String
    public let list: SettingsList
    /// Whether the capability that needs the permission is offered now. Getting Started
    /// reads it where the license is observed, so the step follows a license change.
    public let isOffered: @MainActor @Sendable () -> Bool
    /// Where the permission stands now. It is asked eight times a second while the guide
    /// shows, so it has to answer from the system's current state, and cheaply.
    public let standing: @MainActor @Sendable () -> Standing
    /// Asks macOS for the permission with the system's own prompt, and returns once the
    /// prompt is answered.
    public let request: @MainActor @Sendable () async -> Void

    public init(
        id: String,
        title: String,
        purpose: String,
        requestTitle: String,
        list: SettingsList,
        isOffered: @escaping @MainActor @Sendable () -> Bool,
        standing: @escaping @MainActor @Sendable () -> Standing,
        request: @escaping @MainActor @Sendable () async -> Void
    ) {
        self.id = id
        self.title = title
        self.purpose = purpose
        self.requestTitle = requestTitle
        self.list = list
        self.isOffered = isOffered
        self.standing = standing
        self.request = request
    }
}
