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
                    Text("Discord Webhooks")
                        .font(.headline)
                    Text("Webhook URLs are stored only in your macOS login keychain and never written into your Universal Like Button folder.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            if controller.destinations.isEmpty {
                Text("No Discord webhooks configured yet. Add a channel or thread webhook below to enable manual sends from History and Review, or optional drop-to-send reaction bindings.")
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
                Text("Add Destination")
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 8) {
                    TextField("Name (e.g. Design Inspo)", text: $nameInput)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Destination name")
                    TextField("Channel (optional)", text: $channelLabelInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                        .accessibilityLabel("Channel label (optional)")
                }
                HStack(spacing: 8) {
                    SecureField("https://discord.com/api/webhooks/…", text: $urlInput)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Discord webhook URL")
                    TextField("Server (optional)", text: $guildLabelInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                        .accessibilityLabel("Server label (optional)")
                }
                HStack {
                    if let formError {
                        Label(formError, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    } else {
                        Text("Supports channel webhooks and ?thread_id=<id> thread targets.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Add Webhook") { addDestination() }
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
                            Text("Thread")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                        }
                        if isRevoked {
                            Label("Revoked", systemImage: "exclamationmark.triangle.fill")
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
                Button(isTesting ? "Testing…" : "Send Test") {
                    runTest(for: destination.id)
                }
                .disabled(isTesting)
                Button("Update URL") {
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
                .help("Delete \(destination.name)")
                .accessibilityLabel("Delete \(destination.name)")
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
            Text("Update Webhook URL for \(destination.name)")
                .font(.headline)
            Text("Re-save the Discord webhook URL in your macOS login keychain (for example, after rotating the token or rebuilding locally).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("https://discord.com/api/webhooks/…", text: $replacementURLInput)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("New Discord webhook URL")
            if let replacementError {
                Label(replacementError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { editingURLDestination = nil }
                Button("Save URL") {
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
