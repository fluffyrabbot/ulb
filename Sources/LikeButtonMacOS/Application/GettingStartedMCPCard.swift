// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import SwiftUI

/// Local stdio MCP client setup card on Step 3 of Getting Started.
struct GettingStartedMCPCard: View {
    private enum MCPSnippetFormat: String, CaseIterable, Identifiable {
        case cli
        case json

        var id: String { rawValue }
        var title: String {
            switch self {
            case .cli: "Claude Code"
            case .json: "Claude Desktop / Cursor"
            }
        }
    }

    let mcpCommand: String?

    @State private var mcpFormat: MCPSnippetFormat = .cli
    @State private var copiedMCPCommand = false
    @State private var copiedMCPJSON = false

    var body: some View {
        let command = mcpCommand ?? GettingStartedView.mcpCLICommand()
        let jsonConfig = GettingStartedView.mcpServersJSON(
            executablePath: GettingStartedView.executablePath(from: mcpCommand)
        )
        SetupCard(title: String(localized: "Connect your AI assistant", bundle: .module), systemImage: "terminal") {
            Text("Point Claude Desktop, Claude Code or Cursor to your local folder over stdio MCP (`serve-mcp`). Control-Option-Command-L saves the clipboard under your first reaction with provenance.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
            Picker(String(localized: "Client", bundle: .module), selection: $mcpFormat) {
                ForEach(MCPSnippetFormat.allCases) { format in
                    Text(format.title).tag(format)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            switch mcpFormat {
            case .cli:
                HStack(spacing: 8) {
                    Text(command)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    Button(copiedMCPCommand ? String(localized: "Copied", bundle: .module) : String(localized: "Copy Command", bundle: .module)) {
                        HistoryActions.copyText(command)
                        copiedMCPCommand = true
                    }
                    .controlSize(.small)
                    .task(id: copiedMCPCommand) {
                        guard copiedMCPCommand else { return }
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        copiedMCPCommand = false
                    }
                }
            case .json:
                HStack(alignment: .top, spacing: 8) {
                    Text(jsonConfig)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    Button(copiedMCPJSON ? String(localized: "Copied", bundle: .module) : String(localized: "Copy JSON", bundle: .module)) {
                        HistoryActions.copyText(jsonConfig)
                        copiedMCPJSON = true
                    }
                    .controlSize(.small)
                    .task(id: copiedMCPJSON) {
                        guard copiedMCPJSON else { return }
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        copiedMCPJSON = false
                    }
                }
            }
        }
    }
}

extension GettingStartedView {
    static func defaultMCPExecutablePath(executablePath: String? = Bundle.main.executablePath) -> String {
        if let executablePath, !executablePath.isEmpty {
            return executablePath
        }
        return "/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button"
    }

    static func mcpCLICommand(executablePath: String? = Bundle.main.executablePath) -> String {
        "claude mcp add universal-like-button -- \"\(defaultMCPExecutablePath(executablePath: executablePath))\" serve-mcp"
    }

    static func mcpServersJSON(executablePath: String? = Bundle.main.executablePath) -> String {
        let payload: [String: Any] = [
            "mcpServers": [
                "universal-like-button": [
                    "command": defaultMCPExecutablePath(executablePath: executablePath),
                    "args": ["serve-mcp"],
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ),
            let text = String(data: data, encoding: .utf8)
        else {
            return ""
        }
        return text
    }

    static func executablePath(from customCommand: String?) -> String? {
        guard let customCommand else { return Bundle.main.executablePath }
        let trimmed = customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\""),
           let closingQuote = trimmed.dropFirst().firstIndex(of: "\"") {
            return String(trimmed[trimmed.index(after: trimmed.startIndex)..<closingQuote])
        }
        if let firstToken = trimmed.split(whereSeparator: \.isWhitespace).first {
            return String(firstToken)
        }
        return Bundle.main.executablePath
    }
}
