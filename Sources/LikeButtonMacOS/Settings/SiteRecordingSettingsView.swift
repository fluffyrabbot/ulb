// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// The Site Recording pane: the master switch (or initial notice) over reactions given
/// on supported sites, individual site gesture switches, and Discord Web options.
struct SiteRecordingSettingsView: View {
    @Bindable var recording: RecordingController
    @State private var isShowingDiscordOptionsSheet = false

    private func includes(_ external: ExternalReaction) -> Binding<Bool> {
        Binding { recording.includes(external) } set: { recording.setIncluded(external, $0) }
    }

    private func rowCaption(for site: ExternalReaction.Site) -> String? {
        if site == .discord {
            let dmState = recording.discordIncludeDirectMessages ? "DMs included" : "DMs excluded"
            return "Trigger emoji: \(recording.discordSaveEmoji) · \(dmState)"
        }
        return BrowserSettingsView.siteCaption(for: site)
    }

    var body: some View {
        Form {
            Section {
                SiteRecordingControls(recording: recording)
            }
            Section {
                VStack(spacing: 6) {
                    let sites = ExternalReaction.Site.allCases
                    let notFound = Dictionary(uniqueKeysWithValues: recording.sitesNotFound.map { ($0.site, $0.evidence) })
                    ForEach(Array(sites.enumerated()), id: \.element) { index, site in
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(site.name)
                                if let caption = rowCaption(for: site) {
                                    Text(caption)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let evidence = notFound[site] {
                                    Label {
                                        Text(BrowserSettingsView.notFoundCaption(evidence))
                                            .fixedSize(horizontal: false, vertical: true)
                                    } icon: {
                                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            HStack(spacing: 12) {
                                if site == .discord {
                                    Button("Options…") { isShowingDiscordOptionsSheet = true }
                                        .controlSize(.small)
                                        .disabled(!recording.includes(.saveOnDiscord))
                                }
                                ForEach(ExternalReaction.reactions(on: site), id: \.self) { external in
                                    Toggle(external.gesture.recordTitle, isOn: includes(external))
                                        .toggleStyle(.checkbox)
                                        .accessibilityLabel(external.recordTitle)
                                        .accessibilityHint(external == .saveOnReddit ? "Records post saves on both www.reddit.com and old.reddit.com." : "")
                                }
                            }
                        }
                        if index + 1 < sites.count {
                            Divider()
                        }
                    }
                }
                .disabled(!recording.isRecording)
            } header: {
                Text(BrowserSettingsView.sitesTitle)
            } footer: {
                Text(BrowserSettingsView.recordNote)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $isShowingDiscordOptionsSheet) {
            DiscordRecordingOptionsSheet(recording: recording)
        }
    }
}

/// Configuration sheet for Discord Web trigger-emoji saving and DM exclusion.
struct DiscordRecordingOptionsSheet: View {
    @Bindable var recording: RecordingController
    @Environment(\.dismiss) private var dismiss

    private var emojiChoices: [String] {
        BrowserSettingsView.discordTriggerEmojiChoices.contains(recording.discordSaveEmoji)
            ? BrowserSettingsView.discordTriggerEmojiChoices
            : [recording.discordSaveEmoji] + BrowserSettingsView.discordTriggerEmojiChoices
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Trigger emoji", selection: $recording.discordSaveEmoji) {
                        ForEach(emojiChoices, id: \.self) { emoji in
                            Text(emoji).tag(emoji)
                        }
                    }
                    Toggle(isOn: $recording.discordIncludeDirectMessages) {
                        Text("Include Discord direct messages")
                        Text("Excluded by default so private DMs are not captured automatically or noted in clipboard origin.")
                    }
                } header: {
                    Text("Discord Web")
                } footer: {
                    Text("Clicking the trigger emoji adds a visible reaction on Discord. Changing the trigger emoji affects future clicks only.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}
