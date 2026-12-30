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
                    Text(String(localized: "Optional note", bundle: .module))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(String(localized: "Add a short message above the shared item…", bundle: .module), text: $commentText)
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
                Text(String(localized: "Send to Discord", bundle: .module))
                    .font(.headline)
                Text(headerSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let destination = selectedDestination, destination.hasThreadTarget {
                Text(String(localized: "Thread", bundle: .module))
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
                return String(localized: "Sending the first \(sentCount) of \(items.count) selected items. Saved-source metadata is stripped from uploaded PNG/JPEG images.", bundle: .module)
            }
            return sentCount == 1
                ? String(localized: "1 item · Saved-source metadata is stripped from uploaded PNG/JPEG images.", bundle: .module)
                : String(localized: "\(sentCount) items · Saved-source metadata is stripped from uploaded PNG/JPEG images.", bundle: .module)
        case .digest(let digest, let heading):
            let partLabel = digest.parts.count == 1 ? String(localized: "1 message", bundle: .module) : String(localized: "\(digest.parts.count) messages", bundle: .module)
            let title = heading ?? String(localized: "Sitting Digest", bundle: .module)
            return "\(title) · \(LocalizedCount.items(digest.itemCount)) · \(partLabel)"
        }
    }

    @ViewBuilder private var destinationSection: some View {
        if controller.destinations.isEmpty {
            HStack(spacing: 10) {
                Label(String(localized: "No Discord webhooks configured yet.", bundle: .module), systemImage: "paperplane")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(String(localized: "Configure Webhooks…", bundle: .module)) {
                    dismiss()
                    onManageWebhooks()
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        } else {
            HStack(spacing: 10) {
                Picker(String(localized: "Destination", bundle: .module), selection: Binding<UUID?>(
                    get: { selectedDestination?.id },
                    set: { selectedDestinationID = $0 }
                )) {
                    ForEach(controller.destinations) { destination in
                        Text(destination.hasThreadTarget ? String(localized: "\(destination.name) (Thread)", bundle: .module) : destination.name)
                            .tag(Optional(destination.id))
                    }
                }
                .disabled(isSending || operation != nil)
                Button(String(localized: "Manage…", bundle: .module)) {
                    dismiss()
                    onManageWebhooks()
                }
                .disabled(isSending)
            }
            if let destination = selectedDestination,
               controller.revokedDestinationIDs.contains(destination.id)
            {
                Label(
                    String(localized: "Discord reported this webhook as revoked. Update its URL in Settings before retrying.", bundle: .module),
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
                Text(String(localized: "From Discord DM", bundle: .module))
                    .font(.callout.weight(.semibold))
                Text(selectedDestination.map {
                    String(localized: "At least one item in this selection came from a Discord Direct Message. Confirm you want to share it with \($0.name).", bundle: .module)
                } ?? String(localized: "At least one item in this selection came from a Discord Direct Message. Confirm you want to share it with this channel.", bundle: .module))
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
                                Text(verbatim: "DM")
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
                    Text(String(localized: "Check channel before resending", bundle: .module))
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
                Text(String(localized: "Sending to \(selectedDestination?.name ?? "Discord")…", bundle: .module))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let report {
                Button(String(localized: "Close", bundle: .module)) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if report.hasUnsent, !isSending {
                    Button(String(localized: "Retry", bundle: .module)) {
                        performSend()
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSending)
                Button(String(localized: "Send", bundle: .module)) {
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
            return String(localized: "Confirmed (\(report.confirmedCount) sent to \(report.destinationName))", bundle: .module)
        }
        if report.hasDeliveryUnknown {
            return String(localized: "Delivery Unknown (\(report.confirmedCount) confirmed, \(report.deliveryUnknownCount) unknown)", bundle: .module)
        }
        return String(localized: "Unsent (\(report.confirmedCount) confirmed, \(report.unsentCount) unsent)", bundle: .module)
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
