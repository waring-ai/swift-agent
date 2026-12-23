//
//  AgentConversationPanel.swift
//  SwiftAgentUI
//
//  One agent's conversation to read, with who it is and what it is doing,
//  and a menu to switch to another agent of the team. Fits a floating panel
//  or an inspector column.
//

import SwiftAgent
import SwiftUI

/// One agent's conversation, read-only, under a header with its status, a menu of the other `agents` when there is
/// a `selection` to switch, and the host's own controls.
public struct AgentConversationPanel<Accessory: View>: View {
    private let agent: AgentPresence
    private let items: [ChatTimelineItem]
    private let agents: [AgentPresence]
    private let selection: Binding<String?>?
    private let emptyText: String?
    private let accessory: Accessory

    /// `entries` is the agent's conversation, such as `context.entries` or what a replay shows at its position.
    public init(
        agent: AgentPresence,
        entries: [ContextEntry],
        agents: [AgentPresence] = [],
        selection: Binding<String?>? = nil,
        emptyText: String? = nil,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.agent = agent
        items = ChatTimelineItem.items(in: entries)
        self.agents = agents
        self.selection = selection
        self.emptyText = emptyText
        self.accessory = accessory()
    }

    public var body: some View {
        VStack(spacing: 0) {
            AgentChatHeader(
                name: agent.name,
                activity: agent.activity,
                detail: agent.detail,
                contextUsage: agent.contextUsage
            ) {
                switcher
                accessory
            }
            Divider()
            if items.isEmpty {
                VStack(spacing: 10) {
                    AgentAvatar(name: agent.name, size: 40)
                    Text(emptyText ?? "\(agent.name) hasn't said anything yet.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ChatTranscript(items: items, isWorking: agent.activity.isWorking)
                    .id(agent.id)
            }
        }
    }

    @ViewBuilder
    private var switcher: some View {
        if let selection, agents.count > 1 {
            Menu {
                ForEach(AgentPresence.tree(agents), id: \.agent.id) { row in
                    Button {
                        selection.wrappedValue = row.agent.id
                    } label: {
                        Label(
                            String(repeating: "   ", count: row.depth) + row.agent.name,
                            systemImage: row.agent.id == agent.id ? "checkmark" : (row.agent.activity.isWorking ? "circle.fill" : "circle")
                        )
                    }
                }
            } label: {
                Image(systemName: "chevron.up.chevron.down")
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            #endif
            .fixedSize()
            .help("Show another agent's conversation")
        }
    }
}

extension AgentConversationPanel where Accessory == EmptyView {
    public init(
        agent: AgentPresence,
        entries: [ContextEntry],
        agents: [AgentPresence] = [],
        selection: Binding<String?>? = nil,
        emptyText: String? = nil
    ) {
        self.init(agent: agent, entries: entries, agents: agents, selection: selection, emptyText: emptyText) {
            EmptyView()
        }
    }
}

// MARK: - Previews

#Preview("Conversation panel") {
    AgentConversationPanel(
        agent: AgentPresence(
            InspectorSamples.agent,
            activity: .working("Reading Tokenizer.swift"),
            detail: "frontier",
            contextUsage: InspectorSamples.contextUsage
        ),
        entries: InspectorSamples.context.entries,
        agents: AgentPresence.previewTeam,
        selection: .constant(nil)
    )
    .frame(width: 400, height: 640)
}
