import AppKit
import HoloDiscCore
import SwiftUI
import UniformTypeIdentifiers

/// Native Settings tab for connecting AI agents (Claude Code, Claude Desktop,
/// Cursor, Codex CLI, Antigravity) to the embedded headless `holodisc-mcp`
/// server in one click.
struct MCPServerSettingsSection: View {
    @State private var statuses: [MCPClientStatus] = []
    @AppStorage("holodisc.mcp.readOnlyMode") private var readOnlyMode = false
    @State private var feedbackMessage: String?
    @State private var errorMessage: String?
    @State private var rowErrorMessages: [MCPClientTarget: String] = [:]

    private let installer = HoloDiscMCPInstaller()

    private var detectedUnconnectedCount: Int {
        statuses.filter { $0.isDetected && !$0.isConnected }.count
    }

    private var connectedCount: Int {
        statuses.filter(\.isConnected).count
    }

    var body: some View {
        Section {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Headless Studio MCP")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("Let agents inspect, edit, preview, export ISOs, and burn discs via stdio.")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if detectedUnconnectedCount > 0 {
                    Button("Connect All (\(detectedUnconnectedCount))") {
                        connectAllDetected()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else if connectedCount > 0 {
                    Label("\(connectedCount) Connected", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ok)
                }
            }

            Toggle("Read-only mode (--read-only)", isOn: $readOnlyMode)
                .onChange(of: readOnlyMode) { _, _ in
                    // Re-apply connected configs when switching read-only mode so existing links stay in sync.
                    errorMessage = nil
                    feedbackMessage = nil
                    rowErrorMessages = [:]
                    var failures: [String] = []
                    for st in statuses where st.isConnected {
                        do {
                            try installer.connect(st.target, readOnly: readOnlyMode)
                        } catch {
                            rowErrorMessages[st.target] = error.localizedDescription
                            failures.append("\(st.target.displayName): \(error.localizedDescription)")
                        }
                    }
                    if !failures.isEmpty {
                        errorMessage = failures.joined(separator: " · ")
                    }
                    refresh()
                }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let feedbackMessage {
                Label(feedbackMessage, systemImage: "checkmark.circle.fill")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ok)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        Section("One-Click Connect") {
            ForEach(statuses) { st in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        clientBadge(for: st.target)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(st.target.displayName)
                                    .font(.system(size: 13, weight: .medium))
                                if st.isConnected {
                                    Circle()
                                        .fill(Theme.ok)
                                        .frame(width: 6, height: 6)
                                }
                            }
                            Text(st.configPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                .font(Theme.mono)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer()

                        if st.target == .cursor && !st.isConnected,
                           let deepLink = installer.cursorDeepLinkURL(readOnly: readOnlyMode) {
                            Button("Open in Cursor") {
                                NSWorkspace.shared.open(deepLink)
                                HapticManager.shared.detent()
                            }
                            .controlSize(.small)
                        }

                        if st.isConnected {
                            Button("Disconnect") {
                                disconnect(st.target)
                            }
                            .controlSize(.small)
                        } else {
                            Button("Connect") {
                                connect(st.target)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }

                    if let rowError = rowErrorMessages[st.target] {
                        Label(rowError, systemImage: "exclamationmark.triangle.fill")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.warn)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 32)
                    }
                }
            }
        }

        Section("CLI & Portable Bundle") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Executable")
                        .font(.system(size: 12.5, weight: .medium))
                    Text(installer.resolvedBinaryPath())
                        .font(Theme.mono)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Install CLI Symlink") {
                    installCLISymlink()
                }
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                Button("Copy JSON Config") {
                    copyToPasteboard(installer.jsonConfigSnippet(readOnly: readOnlyMode), label: "Copied MCP JSON config")
                }
                .controlSize(.small)

                Button("Copy Claude CLI Command") {
                    copyToPasteboard(installer.claudeCodeCommand(readOnly: readOnlyMode), label: "Copied claude mcp add command")
                }
                .controlSize(.small)

                Spacer()

                Button("Export .mcpb Bundle…") {
                    exportMCPBundle()
                }
                .controlSize(.small)
            }
        }
        .onAppear {
            refresh()
        }
    }

    @ViewBuilder
    private func clientBadge(for target: MCPClientTarget) -> some View {
        switch target {
        case .claudeCode, .claudeDesktop:
            AIProviderLogoView(kind: .claude, size: 16)
                .frame(width: 22, height: 22)
        case .codex:
            AIProviderLogoView(kind: .codex, size: 16)
                .frame(width: 22, height: 22)
        case .antigravity:
            AIProviderLogoView(kind: .antigravity, size: 16)
                .frame(width: 22, height: 22)
        case .cursor:
            Image(systemName: "cursorarrow.rays")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 22, height: 22)
        }
    }

    private func refresh() {
        statuses = installer.allStatuses()
    }

    private func connect(_ target: MCPClientTarget) {
        errorMessage = nil
        feedbackMessage = nil
        rowErrorMessages[target] = nil
        do {
            try installer.connect(target, readOnly: readOnlyMode)
            HapticManager.shared.confirmation()
            feedbackMessage = "Connected \(target.displayName). Restart the client if it is already open."
            refresh()
        } catch {
            rowErrorMessages[target] = error.localizedDescription
            errorMessage = "\(target.displayName): \(error.localizedDescription)"
        }
    }

    private func disconnect(_ target: MCPClientTarget) {
        errorMessage = nil
        feedbackMessage = nil
        rowErrorMessages[target] = nil
        do {
            try installer.disconnect(target)
            HapticManager.shared.detent()
            feedbackMessage = "Disconnected \(target.displayName)."
            refresh()
        } catch {
            rowErrorMessages[target] = error.localizedDescription
            errorMessage = "\(target.displayName): \(error.localizedDescription)"
        }
    }

    private func connectAllDetected() {
        errorMessage = nil
        feedbackMessage = nil
        rowErrorMessages = [:]
        do {
            let connected = try installer.connectAllDetected(readOnly: readOnlyMode)
            HapticManager.shared.confirmation()
            let names = connected.map(\.displayName).joined(separator: ", ")
            feedbackMessage = connected.isEmpty
                ? "No supported MCP clients detected yet."
                : "Connected \(names)."
            refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func installCLISymlink() {
        errorMessage = nil
        feedbackMessage = nil
        do {
            let link = try installer.installCLISymlink()
            HapticManager.shared.confirmation()
            feedbackMessage = "Linked \(link.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func copyToPasteboard(_ text: String, label: String) {
        errorMessage = nil
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        HapticManager.shared.detent()
        feedbackMessage = label
    }

    private func exportMCPBundle() {
        errorMessage = nil
        feedbackMessage = nil
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "mcpb") ?? .zip]
        panel.nameFieldStringValue = "HoloDisc.mcpb"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try installer.exportMCPBundle(to: url, readOnly: readOnlyMode)
            HapticManager.shared.confirmation()
            feedbackMessage = "Exported \(url.lastPathComponent)."
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
