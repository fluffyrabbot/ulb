// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import LikeButtonHost
import SafeFetch
import SwiftUI

/// Sheet for adding, testing, rotating, and deleting Discord Channel / Thread Webhook
/// destinations. Secret URLs are kept exclusively in the macOS login keychain.
struct DiscordWebhooksSheet: View {
    @Bindable var controller: DiscordWebhookController
    @Environment(\.dismiss) private var dismiss

    @State private var nameInput = ""
    @State private var urlInput = ""
    @State private var channelLabelInput = ""
    @State private var guildLabelInput = ""
    @State private var formError: String?

    @State private var testingDestinationID: UUID?
    @State private var testStatusByID: [UUID: DiscordSendItemStatus] = [:]
    @State private var editingURLDestination: DiscordWebhookDestination?
    @State private var replacementURLInput = ""
    @State private var replacementError: String?

    private var isAddDisabled: Bool {
        nameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Discord Webhooks", bundle: .module))
                        .font(.headline)
                    Text(String(localized: "Webhook URLs are stored only in your macOS login keychain and never written into your Universal Like Button folder.", bundle: .module))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(String(localized: "Done", bundle: .module)) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            if controller.destinations.isEmpty {
                Text(String(localized: "No Discord webhooks configured yet. Add a channel or thread webhook below to enable manual sends from History and Review, or optional drop-to-send reaction bindings.", bundle: .module))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(controller.destinations) { destination in
                            destinationRow(destination)
                        }
                    }
                }
                .frame(maxHeight: 210)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "Add Destination", bundle: .module))
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 8) {
                    TextField(String(localized: "Name (e.g. Design Inspo)", bundle: .module), text: $nameInput)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(String(localized: "Destination name", bundle: .module))
                    TextField(String(localized: "Channel (optional)", bundle: .module), text: $channelLabelInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                        .accessibilityLabel(String(localized: "Channel label (optional)", bundle: .module))
                }
                HStack(spacing: 8) {
                    SecureField("https://discord.com/api/webhooks/…" as String, text: $urlInput)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(String(localized: "Discord webhook URL", bundle: .module))
                    TextField(String(localized: "Server (optional)", bundle: .module), text: $guildLabelInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                        .accessibilityLabel(String(localized: "Server label (optional)", bundle: .module))
                }
                HStack {
                    if let formError {
                        Label(formError, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    } else {
                        Text(String(localized: "Supports channel webhooks and ?thread_id=<id> thread targets.", bundle: .module))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(String(localized: "Add Webhook", bundle: .module)) { addDestination() }
                        .disabled(isAddDisabled)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .sheet(item: $editingURLDestination) { destination in
            updateURLSheet(for: destination)
        }
    }

    private func destinationRow(_ destination: DiscordWebhookDestination) -> some View {
        let isRevoked = controller.revokedDestinationIDs.contains(destination.id)
        let isTesting = testingDestinationID == destination.id
        let testStatus = testStatusByID[destination.id]

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(destination.name)
                            .font(.body.weight(.medium))
                        if destination.hasThreadTarget {
                            Text(String(localized: "Thread", bundle: .module))
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                        }
                        if isRevoked {
                            Label(String(localized: "Revoked", bundle: .module), systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                    }
                    let subtitle = [destination.guildLabel, destination.channelLabel]
                        .compactMap { $0 }
                        .joined(separator: " · ")
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(isTesting ? String(localized: "Testing…", bundle: .module) : String(localized: "Send Test", bundle: .module)) {
                    runTest(for: destination.id)
                }
                .disabled(isTesting)
                Button(String(localized: "Update URL", bundle: .module)) {
                    replacementURLInput = ""
                    replacementError = nil
                    editingURLDestination = destination
                }
                Button(role: .destructive) {
                    deleteDestination(destination.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Delete \(destination.name)", bundle: .module))
                .accessibilityLabel(String(localized: "Delete \(destination.name)", bundle: .module))
            }
            if let testStatus {
                HStack(spacing: 6) {
                    statusBadge(testStatus)
                    Text(testStatus.detailText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func updateURLSheet(for destination: DiscordWebhookDestination) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "Update Webhook URL for \(destination.name)", bundle: .module))
                .font(.headline)
            Text(String(localized: "Re-save the Discord webhook URL in your macOS login keychain (for example, after rotating the token or rebuilding locally).", bundle: .module))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("https://discord.com/api/webhooks/…" as String, text: $replacementURLInput)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(String(localized: "New Discord webhook URL", bundle: .module))
            if let replacementError {
                Label(replacementError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(String(localized: "Cancel", bundle: .module)) { editingURLDestination = nil }
                Button(String(localized: "Save URL", bundle: .module)) {
                    do {
                        try controller.updateDestinationURL(replacementURLInput, for: destination.id)
                        testStatusByID.removeValue(forKey: destination.id)
                        editingURLDestination = nil
                    } catch {
                        replacementError = error.localizedDescription
                    }
                }
                .disabled(replacementURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func statusBadge(_ status: DiscordSendItemStatus) -> some View {
        let color: Color = switch status {
        case .confirmed: .green
        case .unsent: .red
        case .deliveryUnknown: .orange
        }
        return Text(status.badgeTitle)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func addDestination() {
        formError = nil
        do {
            _ = try controller.addDestination(
                name: nameInput,
                rawWebhookURL: urlInput,
                channelLabel: channelLabelInput,
                guildLabel: guildLabelInput
            )
            nameInput = ""
            urlInput = ""
            channelLabelInput = ""
            guildLabelInput = ""
        } catch {
            formError = error.localizedDescription
        }
    }

    private func deleteDestination(_ destinationID: UUID) {
        formError = nil
        do {
            try controller.deleteDestination(destinationID)
            testStatusByID.removeValue(forKey: destinationID)
        } catch {
            formError = error.localizedDescription
        }
    }

    private func runTest(for destinationID: UUID) {
        testingDestinationID = destinationID
        Task { @MainActor in
            let status = await controller.sendTestMessage(to: destinationID)
            testStatusByID[destinationID] = status
            if testingDestinationID == destinationID {
                testingDestinationID = nil
            }
        }
    }
}
