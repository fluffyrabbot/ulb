// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// Previewed outbound Discord webhook confirmation sheet opened from History or Review (`⇧⌘D`).
struct DiscordSendSheet: View {
    let request: DiscordSendRequest
    let isCurrentSession: @MainActor () -> Bool
    @Bindable var controller: DiscordWebhookController
    var onManageWebhooks: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var selectedDestinationID: UUID?
    @State private var commentText = ""
    @State private var isSending = false
    @State private var operation: DiscordDeliveryOperation?
    @State private var report: DiscordSendBatchReport?

    private var selectedDestination: DiscordWebhookDestination? {
        if let selectedDestinationID,
           let match = controller.destinations.first(where: { $0.id == selectedDestinationID })
        {
            return match
        }
        return controller.destinations.first
    }

    private var canSend: Bool {
        !isSending && selectedDestination != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            destinationSection
            if request.containsDirectMessageItem {
                dmWarningBanner
            }
            previewSection
            if case .items = request.content, report == nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Optional note")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Add a short message above the shared item…", text: $commentText)
                        .textFieldStyle(.roundedBorder)
                        .disabled(isSending)
                }
            }
            if let report {
                Divider()
                reportSection(report)
            }
            Divider()
            footer
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            if selectedDestinationID == nil {
                selectedDestinationID = controller.destinations.first?.id
            }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Send to Discord")
                    .font(.headline)
                Text(headerSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let destination = selectedDestination, destination.hasThreadTarget {
                Text("Thread")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
            }
        }
    }

    private var headerSubtitle: String {
        switch request.content {
        case .items(let items):
            let sentCount = min(items.count, DiscordWebhookController.maximumBatchItems)
            if items.count > DiscordWebhookController.maximumBatchItems {
                return "Sending the first \(sentCount) of \(items.count) selected items. Saved-source metadata is stripped from uploaded PNG/JPEG images."
            }
            return sentCount == 1
                ? "1 item · Saved-source metadata is stripped from uploaded PNG/JPEG images."
                : "\(sentCount) items · Saved-source metadata is stripped from uploaded PNG/JPEG images."
        case .digest(let digest, let heading):
            let partLabel = digest.parts.count == 1 ? "1 message" : "\(digest.parts.count) messages"
            let title = heading ?? "Sitting Digest"
            return "\(title) · \(digest.itemCount) \(digest.itemCount == 1 ? "item" : "items") · \(partLabel)"
        }
    }

    @ViewBuilder private var destinationSection: some View {
        if controller.destinations.isEmpty {
            HStack(spacing: 10) {
                Label("No Discord webhooks configured yet.", systemImage: "paperplane")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Configure Webhooks…") {
                    dismiss()
                    onManageWebhooks()
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        } else {
            HStack(spacing: 10) {
                Picker("Destination", selection: Binding<UUID?>(
                    get: { selectedDestination?.id },
                    set: { selectedDestinationID = $0 }
                )) {
                    ForEach(controller.destinations) { destination in
                        let suffix = destination.hasThreadTarget ? " (Thread)" : ""
                        Text("\(destination.name)\(suffix)").tag(Optional(destination.id))
                    }
                }
                .disabled(isSending || operation != nil)
                Button("Manage…") {
                    dismiss()
                    onManageWebhooks()
                }
                .disabled(isSending)
            }
            if let destination = selectedDestination,
               controller.revokedDestinationIDs.contains(destination.id)
            {
                Label(
                    "Discord reported this webhook as revoked. Update its URL in Settings before retrying.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }
        }
    }

    private var dmWarningBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("From Discord DM")
                    .font(.callout.weight(.semibold))
                Text("At least one item in this selection came from a Discord Direct Message. Confirm you want to share it with \(selectedDestination?.name ?? "this channel").")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var previewSection: some View {
        switch request.content {
        case .items(let items):
            let bounded = Array(items.prefix(DiscordWebhookController.maximumBatchItems))
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(bounded) { item in
                        HStack(spacing: 8) {
                            Image(systemName: iconName(for: item))
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            Text(History.title(of: item))
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if DiscordWebhookController.containsDirectMessageItem(in: [item]) {
                                Text("DM")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.15), in: Capsule())
                            }
                        }
                    }
                }
                .padding(10)
            }
            .frame(maxHeight: 150)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

        case .digest(let digest, _):
            ScrollView {
                Text(digest.parts.joined(separator: "\n\n---\n\n"))
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 170)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func reportSection(_ report: DiscordSendBatchReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(reportHeadline(for: report))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if report.hasDeliveryUnknown {
                    Text("Check channel before resending")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(report.entries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            statusPill(entry.status)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.label)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(entry.status.detailText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                        }
                    }
                }
            }
            .frame(maxHeight: 130)
        }
    }

    private var footer: some View {
        HStack {
            if isSending {
                ProgressView()
                    .controlSize(.small)
                Text("Sending to \(selectedDestination?.name ?? "Discord")…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let report {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if report.hasUnsent, !isSending {
                    Button("Retry") {
                        performSend()
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSending)
                Button("Send") {
                    performSend()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canSend)
            }
        }
    }

    private func performSend() {
        let destinationID = selectedDestination?.id
        guard isCurrentSession(), !isSending, operation != nil || destinationID != nil else { return }
        isSending = true
        Task { @MainActor in
            defer { isSending = false }
            guard isCurrentSession() else { return }
            if let operation {
                await controller.retry(operation)
                report = operation.report
            } else if let destinationID {
                let next: DiscordDeliveryOperation
                switch request.content {
                case .items(let items):
                    next = await controller.deliverItems(items, in: request.store, to: destinationID, comment: commentText)
                case .digest(let digest, _):
                    next = await controller.deliverDigest(digest, to: destinationID)
                }
                operation = next
                report = next.report
            }
        }
    }

    private func iconName(for item: Item) -> String {
        switch item.payload {
        case .image: "photo"
        case .file(let name): History.isVideo(fileName: name) ? "film" : "doc"
        case .link: "link"
        case .text: "text.alignleft"
        }
    }

    private func reportHeadline(for report: DiscordSendBatchReport) -> String {
        if report.isAllConfirmed {
            return "Confirmed (\(report.confirmedCount) sent to \(report.destinationName))"
        }
        if report.hasDeliveryUnknown {
            return "Delivery Unknown (\(report.confirmedCount) confirmed, \(report.deliveryUnknownCount) unknown)"
        }
        return "Unsent (\(report.confirmedCount) confirmed, \(report.unsentCount) unsent)"
    }

    private func statusPill(_ status: DiscordSendItemStatus) -> some View {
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
}
