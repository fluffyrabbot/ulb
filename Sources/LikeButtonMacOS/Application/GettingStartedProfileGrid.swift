// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

/// Offered-profile banner, status line, and keyboard-navigable preset grid on Step 1 of Getting Started.
struct GettingStartedProfileSection: View {
    @Bindable var state: GettingStartedState
    let profileController: ArchiveProfileController?
    let chooseReactions: () -> Void

    @State private var slowProfileID: String?
    @FocusState private var focusedProfileID: String?

    var body: some View {
        if let offered = state.offeredProfile {
            offeredBanner(for: offered)
        }

        VStack(alignment: .leading, spacing: 5) {
            Text(String(localized: "Choose a starting setup (optional)", bundle: .module))
                .font(.headline)
            Text(String(localized: "Click a card to update your button, site recording and History right away. Your files and custom folders stay in place.", bundle: .module))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            setupStatus
            profileGrid
        }
    }

    private func offeredBanner(for profile: ArchiveProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Setup offered from a link: \(profile.localizedTitle)", bundle: .module))
                .font(.headline)
            Text(profile.localizedSummary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let preview = profileController?.previewSummary(for: profile) {
                Text(preview)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(String(localized: "Apply \(profile.localizedTitle)", bundle: .module)) {
                    if let profileController { state.select(profile, using: profileController) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(profileController == nil)
                Button(String(localized: "Dismiss", bundle: .module)) {
                    state.offeredProfile = nil
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
        )
    }

    private var setupStatus: some View {
        let message = statusMessage
        return HStack(spacing: 8) {
            Text(message)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.secondary)
                .help(message)
                .accessibilityLabel(message)
            if state.pendingProfile == nil, let profileController, let retry = profileController.retryProfile {
                Button(String(localized: "Retry", bundle: .module)) { state.select(retry, using: profileController) }
                    .controlSize(.small)
                    .accessibilityLabel(String(localized: "Retry \(retry.localizedTitle)", bundle: .module))
            }
        }
        .task(id: state.pendingProfile?.id) {
            slowProfileID = nil
            guard let id = state.pendingProfile?.id else { return }
            do {
                try await Task.sleep(for: .milliseconds(200))
                if !Task.isCancelled { slowProfileID = id }
            } catch {}
        }
    }

    private var statusMessage: String {
        if let pending = state.pendingProfile, slowProfileID == pending.id {
            return String(localized: "Applying \(pending.localizedTitle)…", bundle: .module)
        }
        if let outcome = profileController?.lastOutcome { return outcome }
        if let profile = profileController?.activeProfile { return String(localized: "Last applied setup · \(profile.localizedTitle)", bundle: .module) }
        return String(localized: "You can change any individual setting later in Settings.", bundle: .module)
    }

    private var profileGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 7) {
            ForEach(ArchiveProfile.all) { profile in
                profileCard(profile)
            }
            customReactionsCard
        }
    }

    private var profileGridFocusIDs: [String] {
        ArchiveProfile.all.map(\.id) + [GettingStartedView.customReactionsFocusID]
    }

    private func handleProfileGridKey(_ press: KeyPress, at focusID: String) -> KeyPress.Result {
        let ids = profileGridFocusIDs
        guard let index = ids.firstIndex(of: focusID) else { return .ignored }
        let offset = switch press.key {
        case .leftArrow: -1
        case .rightArrow: 1
        case .upArrow: -2
        default: 2
        }
        let next = index + offset
        guard ids.indices.contains(next) else { return .ignored }
        focusedProfileID = ids[next]
        return .handled
    }

    private var customReactionsCard: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button {
            chooseReactions()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline)
                        .foregroundStyle(Color.accentColor)
                    Text(String(localized: "Edit Reactions…", bundle: .module))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                Text(String(localized: "Change individual reactions in Settings without applying a preset.", bundle: .module))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.primary.opacity(0.025), in: shape)
            .overlay(
                shape.strokeBorder(Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(state.pendingProfile != nil)
        .focused($focusedProfileID, equals: GettingStartedView.customReactionsFocusID)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            handleProfileGridKey(press, at: GettingStartedView.customReactionsFocusID)
        }
        .help(String(localized: "Change individual reactions without applying a setup.", bundle: .module))
    }

    private func profileCard(_ profile: ArchiveProfile) -> some View {
        let isSelected = state.selectedProfileID(using: profileController) == profile.id
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button {
            if let profileController { state.select(profile, using: profileController) }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(profile.localizedTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .font(.subheadline)
                        .opacity(isSelected ? 1 : 0)
                        .accessibilityHidden(true)
                }
                HStack(spacing: 4) {
                    ForEach(profile.reactionSet.entries) { entry in
                        let face = Self.face(of: entry.reaction, style: profile.symbolStyle)
                        Image(nsImage: ReactionArtwork.image(of: face, side: 16))
                            .accessibilityHidden(true)
                    }
                }
                Text(profile.localizedBehaviorSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.045), in: shape)
            .overlay {
                if isSelected {
                    shape.strokeBorder(Color.accentColor, lineWidth: 1.5)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(profileController == nil)
        .focused($focusedProfileID, equals: profile.id)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            handleProfileGridKey(press, at: profile.id)
        }
        .accessibilityLabel(profile.localizedTitle)
        .accessibilityValue(isSelected ? (state.pendingProfile == nil ? String(localized: "Last applied setup", bundle: .module) : String(localized: "Applying", bundle: .module)) : "")
        .accessibilityHint(String(localized: "\(profile.localizedBehaviorSummary). Applies these settings immediately.", bundle: .module))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static func face(of reaction: Reaction, style: SymbolStyle) -> ReactionFace {
        if style == .emoji, let emoji = reaction.emoji { return .emoji(emoji) }
        return .icon(reaction.icon)
    }
}
