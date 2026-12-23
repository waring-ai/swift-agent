//
//  AgentChatView.swift
//  SwiftAgentUI
//
//  A complete chat with one agent: header, transcript, composer, and what
//  to do when a turn fails or is stopped. Built from the chat components,
//  which hosts can also compose themselves.
//

import SwiftAgent
import SwiftUI

/// A chat with the agent `session` runs: send messages, follow its tool calls, stop it, retry or edit.
public struct AgentChatView: View {
    @ObservedObject private var session: AgentChatSession
    private let title: String?
    private let placeholder: String
    private let suggestions: [String]
    private let allowsAttachments: Bool
    private let showsToolActivity: Bool
    private let workspace: (any ChatWorkspace)?

    @State private var draft = ""
    @State private var attachments: [ChatContentPart] = []
    @State private var dropped: [ChatDrop.Item] = []
    @State private var isDropTargeted = false

    /// `title` names the agent in the header, defaulting to the session's agent; with neither, there is no header, and
    /// how full the agent's context is shows under the composer instead.
    /// `suggestions` are prompts offered, one tap to send, while the conversation is empty. With a `workspace`, files the
    /// person drops or attaches are copied into it and tagged in the message by path (see `ChatWorkspace`).
    public init(
        session: AgentChatSession,
        title: String? = nil,
        placeholder: String = "Message",
        suggestions: [String] = [],
        allowsAttachments: Bool = true,
        showsToolActivity: Bool = true,
        workspace: (any ChatWorkspace)? = nil
    ) {
        self.session = session
        self.title = title
        self.placeholder = placeholder
        self.suggestions = suggestions
        self.allowsAttachments = allowsAttachments
        self.showsToolActivity = showsToolActivity
        self.workspace = workspace
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let name {
                AgentChatHeader(name: name, status: session.status, contextUsage: session.contextUsage)
                Divider()
            }
            Group {
                if session.timeline.isEmpty && !session.isWorking {
                    emptyState
                } else {
                    ChatTranscript(
                        items: session.timeline,
                        isWorking: session.isWorking,
                        showsToolActivity: showsToolActivity
                    ) {
                        problem
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if isDropTargeted {
                    ChatDropHighlight()
                }
            }
            // The whole conversation takes drops, since the composer's focused text field takes a dropped file as
            // its path.
            .onDrop(of: allowsAttachments ? ChatDrop.types : [], isTargeted: $isDropTargeted) { providers in
                Task { dropped += await ChatDrop.items(from: providers) }
                return true
            }
            ChatComposer(
                text: $draft,
                attachments: $attachments,
                isWorking: session.isWorking,
                placeholder: placeholder,
                allowsAttachments: allowsAttachments,
                workspace: workspace,
                onSend: send,
                onStop: session.stop
            )
            .attaching(droppedElsewhere: $dropped)
            .padding(12)
            // Under a host's own header, or none, the gauge goes by the composer instead.
            if name == nil, let usage = session.contextUsage {
                ContextUsageGauge(usage)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
            }
        }
    }

    // MARK: - Parts

    private var emptyState: some View {
        VStack(spacing: 14) {
            AgentAvatar(name: name ?? "Agent", size: 48)
            Text(name.map { "Ask \($0) anything" } ?? "Start a conversation")
                .font(.title3.weight(.semibold))
            if !suggestions.isEmpty {
                VStack(spacing: 8) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button(suggestion) {
                            session.send(suggestion)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .padding()
    }

    @ViewBuilder
    private var problem: some View {
        if session.pendingPrompt != nil {
            switch session.status {
            case .failed(let message):
                ChatTurnProblem(
                    message: "Couldn't get a reply. \(message)",
                    isError: true,
                    onRetry: session.retry,
                    onEdit: edit
                )
            case .stopped:
                ChatTurnProblem(
                    message: "Stopped before the agent replied.",
                    isError: false,
                    onRetry: session.retry,
                    onEdit: edit
                )
            case .idle, .working:
                EmptyView()
            }
        }
    }

    // MARK: - Helpers

    private var name: String? { title ?? session.agent?.name }

    private func send() {
        let isSent = if workspace != nil {
            session.send(ChatWorkspaceTags.prompt(text: draft, attachments: attachments))
        } else {
            session.send(draft, attachments: attachments)
        }
        guard isSent else { return }
        draft = ""
        attachments = []
    }

    private func edit() {
        guard let prompt = session.discardPendingPrompt() else { return }
        if workspace != nil {
            (draft, attachments) = ChatWorkspaceTags.draft(from: prompt)
        } else {
            draft = prompt.compactMap(\.text).joined(separator: "\n")
            attachments = prompt.filter { $0.attachment != nil }
        }
    }
}

/// Over the conversation while files are dragged onto it.
private struct ChatDropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            .background(
                Color.accentColor.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay {
                Label("Drop to attach", systemImage: "paperclip")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
            }
            .padding(8)
            .allowsHitTesting(false)
    }
}

/// Under a prompt the agent didn't answer: why, and buttons to retry it or take it back to edit.
struct ChatTurnProblem: View {
    let message: String
    let isError: Bool
    let onRetry: () -> Void
    let onEdit: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Spacer(minLength: 60)
            Image(systemName: isError ? "exclamationmark.circle.fill" : "stop.circle")
                .foregroundStyle(isError ? Color.red : Color.secondary)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
            Button("Retry", action: onRetry)
            Button("Edit", action: onEdit)
        }
        .controlSize(.small)
    }
}

// MARK: - Previews

#Preview("Chat") {
    AgentChatView(
        session: AgentChatSession(context: InspectorSamples.context, agent: InspectorSamples.agent) { context, prompt, _ in
            try await Task.sleep(for: .seconds(1))
            var context = context
            context.append(ChatMessage(role: "user", parts: prompt), turnID: "preview", round: 1)
            context.append(ChatMessage(role: "assistant", content: "Previews answer after a second."),
                           turnID: "preview", round: 1)
            return AgentTurnResult(reply: "", messages: context.history, toolCalls: [], spend: .zero,
                                   durationMs: "1.0s", context: context)
        },
        suggestions: ["What changed in the parser?"]
    )
    .frame(width: 640, height: 720)
}
