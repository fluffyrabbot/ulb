// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

struct AskArchiveRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let sessionID: UUID
    let initialPackName: String?

    init(sessionID: UUID, initialPackName: String? = nil) {
        self.sessionID = sessionID
        self.initialPackName = initialPackName
    }
}

/// "Ask Your Archive" (`⌘K`): local-first grounded Q&A backed by Apple Foundation Models,
/// loopback-enforced Ollama / LM Studio, or zero-dependency deterministic local extractive synthesis,
/// always citing exact local items and files.
struct AskArchiveSheet: View {
    let request: AskArchiveRequest
    let history: History
    @Environment(\.dismiss) private var dismiss

    @State private var questionText = ""
    @State private var selectedPackName: String?
    @State private var availablePacks: [MCPContextPack] = []
    @State private var llmSettings: LocalLLMSettings = .default
    @State private var answer: ArchiveAnswer?
    @State private var errorMessage: String?
    @State private var isAsking = false
    @FocusState private var isQuestionFocused: Bool

    init(request: AskArchiveRequest, history: History) {
        self.request = request
        self.history = history
        _selectedPackName = State(initialValue: request.initialPackName)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            promptBar
            Divider()
            resultBody
        }
        .frame(minWidth: 680, idealWidth: 760, minHeight: 460, idealHeight: 560)
        .onAppear {
            availablePacks = history.contextPacks.contextPacks()
            llmSettings = history.contextPacks.localLLMSettings()
            if selectedPackName == nil {
                selectedPackName = history.activeMCPPackName
            }
            isQuestionFocused = true
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Label("Ask Your Archive", systemImage: "sparkles")
                    .font(.headline)
                Text("Grounded local Q&A citing exact items and files on this Mac · Backend: \(llmSettings.backend.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Configure LLM…") {
                dismiss()
                history.beginContextPacks(tab: .localLLM)
            }
            .controlSize(.small)
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var promptBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Ask a question about your saved links, notes, OCR, or transcripts…", text: $questionText)
                    .textFieldStyle(.roundedBorder)
                    .focused($isQuestionFocused)
                    .onSubmit { submitQuestion() }
                    .accessibilityIdentifier("ask-archive-question-field")

                Button {
                    submitQuestion()
                } label: {
                    Label(isAsking ? "Thinking…" : "Ask", systemImage: "arrow.up.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isAsking || questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("ask-archive-submit-button")
            }

            HStack(spacing: 10) {
                Text("Scope:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Context Pack", selection: $selectedPackName) {
                    Text("Entire Active Archive").tag(String?.none)
                    ForEach(availablePacks) { pack in
                        Text("Pack: \(pack.title) (\(pack.name))").tag(String?.some(pack.name))
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 280)

                Spacer()
                if llmSettings.backend == .ollama || llmSettings.backend == .lmStudio {
                    let hostLabel = llmSettings.allowRemoteHost ? "Remote Opt-In" : "Loopback Only"
                    Label(hostLabel, systemImage: llmSettings.allowRemoteHost ? "network" : "lock.shield")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.quaternary.opacity(0.18))
    }

    private var resultBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if isAsking {
                    ProgressView("Searching local archive and grounding citations…")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 36)
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label("Could Not Answer", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else if let answer {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Answer")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if let model = answer.modelUsed {
                                Text("\(answer.backendUsed) · \(model)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(answer.backendUsed)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Button("Copy") {
                                HistoryActions.copyText(answer.answerMarkdown)
                            }
                            .controlSize(.small)
                        }

                        Text(answer.answerMarkdown)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if !answer.citations.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Citations (\(answer.citations.count))")
                                .font(.subheadline.weight(.semibold))
                            ForEach(answer.citations) { citation in
                                citationCard(citation)
                            }
                        }
                    }
                } else {
                    ContentUnavailableView {
                        Label("Ask Your Local Archive", systemImage: "text.magnifyingglass")
                    } description: {
                        Text("Press Return to query saved links, notes, OCR text, PDFs, and transcripts. Every answer cites exact local items you can reveal immediately.")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                }
            }
            .padding(16)
        }
    }

    private func citationCard(_ citation: ArchiveCitation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("[\(citation.index)]")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                Text(citation.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(citation.reactionTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let site = citation.site {
                    Text("· \(site)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(citation.excerpt)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            HStack(spacing: 10) {
                Text(citation.itemID.rawValue)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Reveal in History") {
                    dismiss()
                    history.revealItem(citation.itemID)
                }
                .controlSize(.small)
                Button("Show in Finder") {
                    history.desktop.revealInFinder([URL(fileURLWithPath: citation.filePath)])
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
    }

    private func submitQuestion() {
        let trimmed = questionText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isAsking else { return }
        isAsking = true
        errorMessage = nil
        let pack = selectedPackName
        Task { @MainActor in
            defer { isAsking = false }
            do {
                answer = try await history.askArchive(question: trimmed, packName: pack)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
