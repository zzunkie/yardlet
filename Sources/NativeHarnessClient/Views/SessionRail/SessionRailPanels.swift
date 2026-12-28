import SwiftUI

struct AgentRunPane: View {
    let title: String
    let run: AgentRun?
    let kept: KeptAgentRun?
    let workspaceURL: URL
    var actions = ConversationActions()
    var onStop: ((AgentRun) -> Void)? = nil
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            WorkSurfaceHeader(title: title, systemName: "person.2", workspaceURL: workspaceURL,
                              onClose: onClose) {
                if let run, !run.state.isFinished, let onStop {
                    ParityIconButton(systemName: "stop.circle", help: L10n.string("Stop agent")) { onStop(run) }
                }
            }
            if let run {
                if let state = run.codexState, state.thread?.turns.isEmpty == false {
                    ConversationTimeline(source: .codex(state, workspaceURL: run.workspaceURL, historySelection: nil),
                                         placement: .panel, actions: actions)
                } else if !run.entries.isEmpty {
                    ConversationTimeline(
                        source: .transcript(entries: run.entries, harness: run.harness,
                                            status: run.state.isFinished ? .ready : .running,
                                            latestTurnIsComplete: run.state == .completed),
                        placement: .panel, actions: actions)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if let kept, !kept.entries.isEmpty {
                ConversationTimeline(
                    source: .transcript(entries: kept.entries, harness: HarnessKind(rawValue: kept.harness),
                                        status: .ready, latestTurnIsComplete: kept.state == "completed"),
                    placement: .panel)
            } else {
                WorkSurfaceEmptyState(title: L10n.string("Child conversation unavailable"),
                                      message: L10n.string("This subagent's conversation was not kept."),
                                      systemName: "text.bubble")
            }
        }
        .environment(\.transcriptWorkspaceURL, workspaceURL)
    }
}

struct CodexChildThreadPane: View {
    let threadID: String
    let title: String
    let workspaceURL: URL
    let refreshKey: String
    let load: @MainActor () async throws -> CodexTaskState
    let onClose: () -> Void
    @State private var state: CodexTaskState?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        VStack(spacing: 0) {
            WorkSurfaceHeader(title: title, systemName: "person.2", workspaceURL: workspaceURL, onClose: onClose) {
                ParityIconButton(systemName: "arrow.clockwise", help: L10n.string("Refresh")) {
                    Task { await refresh() }
                }
                .disabled(loading)
            }
            if let state, state.thread?.turns.isEmpty == false {
                ConversationTimeline(source: .codex(state, workspaceURL: workspaceURL, historySelection: nil),
                                     placement: .panel)
            } else if let error {
                WorkSurfaceEmptyState(title: L10n.string("Child conversation unavailable"), message: error,
                                      systemName: "text.bubble")
            } else if loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                WorkSurfaceEmptyState(title: L10n.string("No child conversation yet"), systemName: "text.bubble")
            }
        }
        .environment(\.transcriptWorkspaceURL, workspaceURL)
        .task(id: "\(threadID)|\(refreshKey)") { await refresh() }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        do {
            let read = try await load()
            guard !Task.isCancelled else { return }
            if read != state { state = read }
            error = nil
        } catch {
            guard !Task.isCancelled, state == nil else { return }
            self.error = error.localizedDescription
        }
    }
}

struct AntigravitySubagentPane: View {
    let conversationID: String
    let title: String
    let workspaceURL: URL
    let refreshKey: String
    let load: @MainActor () async throws -> AntigravityTranscript
    let onClose: () -> Void
    @State private var transcript: AntigravityTranscript?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        VStack(spacing: 0) {
            WorkSurfaceHeader(title: title, systemName: "person.2", workspaceURL: workspaceURL, onClose: onClose) {
                ParityIconButton(systemName: "arrow.clockwise", help: L10n.string("Refresh")) {
                    Task { await refresh() }
                }
                .disabled(loading)
            }
            if let transcript, !transcript.entries.isEmpty {
                ConversationTimeline(
                    source: .transcript(entries: transcript.entries, harness: .antigravityCLI,
                                        status: .ready, latestTurnIsComplete: true),
                    placement: .panel)
            } else if let error {
                WorkSurfaceEmptyState(title: L10n.string("Child conversation unavailable"), message: error,
                                      systemName: "text.bubble")
            } else if loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                WorkSurfaceEmptyState(title: L10n.string("No child conversation yet"), systemName: "text.bubble")
            }
        }
        .environment(\.transcriptWorkspaceURL, workspaceURL)
        .task(id: "\(conversationID)|\(refreshKey)") { await refresh() }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        do {
            let read = try await load()
            guard !Task.isCancelled else { return }
            if read != transcript { transcript = read }
            error = nil
        } catch {
            guard !Task.isCancelled, transcript == nil else { return }
            self.error = error.localizedDescription
        }
    }
}

struct BackgroundOutputPane: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let title: String
    let workspaceURL: URL
    let isRunning: Bool
    let read: @MainActor () async -> (text: String, isTruncated: Bool)?
    let onClose: () -> Void
    @State private var output: (text: String, isTruncated: Bool)?
    @State private var hasRead = false

    var body: some View {
        VStack(spacing: 0) {
            WorkSurfaceHeader(title: title, systemName: "terminal", workspaceURL: workspaceURL, onClose: onClose) {
                if let output, !output.text.isEmpty {
                    ParityIconButton(systemName: "doc.on.doc", help: L10n.string("Copy output")) {
                        TranscriptClipboard.copy(output.text)
                    }
                }
            }
            if let output, !output.text.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            if output.isTruncated {
                                Text(L10n.string("(Earlier output not shown)"))
                                    .font(.yardlet(.caption, scale: interfaceScale))
                                    .foregroundStyle(.secondaryText)
                            }
                            Text(output.text)
                                .font(.system(size: 11.5 * interfaceScale, design: .monospaced)).fontDesign(nil)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Color.clear.frame(height: 1).id("end")
                        }
                        .padding(12)
                    }
                    .onChange(of: output.text) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                    .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                }
            } else if hasRead {
                WorkSurfaceEmptyState(title: L10n.string(output == nil ? "Output unavailable" : "No output yet"),
                                      systemName: "terminal")
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(ParityTheme.canvas)
        .task(id: "\(title)|\(isRunning)") { await follow() }
    }

    private func follow() async {
        while !Task.isCancelled {
            let next = await read().map { (text: TerminalEscapes.stripped($0.text), isTruncated: $0.isTruncated) }
            guard !Task.isCancelled else { return }
            if next?.text != output?.text || next?.isTruncated != output?.isTruncated { output = next }
            hasRead = true
            guard isRunning else { return }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
