//
//  ScenarioDetailView.swift
//  SwiftAgentGallery
//
//  One scenario: what it demonstrates, controls to run or replay it, and
//  its run as a chat, in the inspector for one agent, or live across all.
//

import SwiftAgent
import SwiftAgentUI
import SwiftUI

/// A scenario's description, controls and inspector.
struct ScenarioDetailView: View {
    @ObservedObject var session: ScenarioSession

    @State private var mode: ScenarioSession.Mode
    @State private var agentID: String?
    @State private var isExporting = false

    init(session: ScenarioSession, mode: ScenarioSession.Mode = .chat) {
        self.session = session
        _mode = State(initialValue: mode)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScenarioHeader(session: session)
            controls
            if !session.run.failures.isEmpty {
                ScenarioFailureBanner(failures: session.run.failures)
            }
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { session.startIfNeeded() }
        .fileExporter(
            isPresented: $isExporting,
            document: selectedConversation.map { ContextDocument(context: $0.context) },
            contentType: .json,
            defaultFilename: exportName
        ) { _ in }
    }

    // MARK: - Parts

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("Mode", selection: $mode) {
                ForEach(ScenarioSession.Mode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            if mode != .live && session.run.conversations.count > 1 {
                Picker("Agent", selection: agentBinding) {
                    ForEach(session.run.conversations) { conversation in
                        Text(conversation.agent.name).tag(conversation.id)
                    }
                }
                .fixedSize()
            }

            Spacer()

            if session.isRunning {
                ProgressView()
                    .controlSize(.small)
            }
            Button {
                session.start()
            } label: {
                Label("Run Again", systemImage: "arrow.clockwise")
            }
            .help("Run the scenario again from the start.")
            Button {
                mode = .live
                session.start(latency: ScenarioSession.replayLatency)
            } label: {
                Label("Replay", systemImage: "play")
            }
            .help("Run the scenario slowly and watch requests arrive in the live inspector.")
            Button {
                isExporting = true
            } label: {
                Label("Export…", systemImage: "square.and.arrow.up")
            }
            .disabled(selectedConversation == nil)
            .help("Save this agent's conversation as JSON, to open here again or use as a fixture.")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .chat:
            if let conversation = selectedConversation {
                VStack(spacing: 0) {
                    AgentChatHeader(
                        name: conversation.agent.name,
                        status: session.isRunning ? .working : .idle,
                        detail: mock(of: conversation)?.model,
                        contextUsage: contextUsage(of: conversation)
                    )
                    Divider()
                    ChatTranscript(context: conversation.context)
                }
                .id("chat-\(conversation.id)-\(session.generation)")
            } else {
                ProgressView("Running \(session.scenario.title)…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .inspector:
            if let conversation = selectedConversation {
                AgentInspector(
                    context: conversation.context,
                    exchanges: session.store.exchanges(forAgent: conversation.agent.id),
                    contextUsage: contextUsage(of: conversation)
                )
                .id("\(conversation.id)-\(session.generation)")
            } else {
                ProgressView("Running \(session.scenario.title)…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .live:
            LiveAgentInspector(store: session.store)
                .id(session.generation)
        }
    }

    // MARK: - Helpers

    private var selectedConversation: ScenarioRun.Conversation? {
        let conversations = session.run.conversations
        return conversations.first { $0.id == agentID } ?? conversations.first
    }

    private func mock(of conversation: ScenarioRun.Conversation) -> MockAgent? {
        session.scenario.agents.first { $0.identity == conversation.agent }
    }

    private func contextUsage(of conversation: ScenarioRun.Conversation) -> ContextUsage? {
        mock(of: conversation)?.compaction.contextUsage(of: conversation.context)
    }

    private var agentBinding: Binding<String> {
        Binding(get: { selectedConversation?.id ?? "" }, set: { agentID = $0 })
    }

    private var exportName: String {
        let agent = selectedConversation?.agent.id ?? "conversation"
        return "\(session.scenario.id).\(agent).json"
    }
}

// MARK: - Previews

#Preview("Basics") {
    ScenarioDetailView(session: ScenarioSession(scenario: .multiTurnChat))
        .frame(width: 1_000, height: 720)
}

#Preview("Tools") {
    ScenarioDetailView(session: ScenarioSession(scenario: .repositoryResearch))
        .frame(width: 1_000, height: 720)
}

// The next two are about what the model is sent, so they open in the inspector.
#Preview("Prompt") {
    ScenarioDetailView(session: ScenarioSession(scenario: .promptAnatomy), mode: .inspector)
        .frame(width: 1_000, height: 720)
}

#Preview("Compaction") {
    ScenarioDetailView(session: ScenarioSession(scenario: .llmSummary), mode: .inspector)
        .frame(width: 1_000, height: 720)
}

#Preview("Failures") {
    ScenarioDetailView(session: ScenarioSession(scenario: .endpointFailures))
        .frame(width: 1_000, height: 720)
}

#Preview("Multiple agents") {
    ScenarioDetailView(session: ScenarioSession(scenario: .coordinatorAndHelpers))
        .frame(width: 1_000, height: 720)
}
