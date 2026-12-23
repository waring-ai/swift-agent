//
//  AgentRoster.swift
//  SwiftAgentUI
//
//  The agents of an app or a team in a list: who reports to whom, what each
//  is doing, and which one is selected. Fits a sidebar or a floating panel.
//

import SwiftAgent
import SwiftUI

/// A list of agents, indented under the agent they report to, with what each is doing and how full its
/// context is. Selecting one sets `selection` to its id; selecting it again clears it.
public struct AgentRoster: View {
    private let title: String
    private let agents: [AgentPresence]
    @Binding private var selection: String?

    public init(_ title: String = "Agents", agents: [AgentPresence], selection: Binding<String?>) {
        self.title = title
        self.agents = agents
        _selection = selection
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(AgentPresence.tree(agents), id: \.agent.id) { row in
                        AgentRosterRow(agent: row.agent, depth: row.depth, isSelected: row.agent.id == selection) {
                            selection = selection == row.agent.id ? nil : row.agent.id
                        }
                    }
                }
                .padding(8)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            FloatingPanelCloseButton()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var summary: String {
        let working = agents.filter(\.activity.isWorking).count
        let failed = agents.filter { $0.activity.failure != nil }.count
        var parts = [agents.count == 1 ? "1 agent" : "\(agents.count) agents"]
        if working > 0 { parts.append("\(working) working") }
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.joined(separator: " · ")
    }
}

/// One agent in the roster.
struct AgentRosterRow: View {
    let agent: AgentPresence
    let depth: Int
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 10) {
                AgentAvatar(name: agent.name, size: 30)
                    .overlay(alignment: .bottomTrailing) {
                        AgentActivityDot(activity: agent.activity, size: 9)
                            .padding(1.5)
                            .background(Circle().fill(.background))
                            .offset(x: 3, y: 3)
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.name)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(statusLine)
                        .font(.caption)
                        .foregroundStyle(agent.activity.isWorking ? Color.blue : Color.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if let usage = agent.contextUsage {
                    ContextUsageGauge(usage, style: .percentage)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .padding(.leading, CGFloat(depth) * 18)
            .contentShape(Rectangle())
            .background(
                isSelected ? Color.accentColor.opacity(0.16) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .help(agent.activity.failure ?? agent.name)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var statusLine: String {
        [agent.activity.title, agent.detail].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Previews

#Preview("Roster") {
    AgentRoster(agents: AgentPresence.previewTeam, selection: .constant("helper.tester"))
        .frame(width: 300, height: 360)
}

extension AgentPresence {
    static let previewTeam: [AgentPresence] = [
        AgentPresence(AgentIdentity(id: "coordinator", name: "Coordinator"), activity: .idle, detail: "frontier-large",
                      contextUsage: ContextUsage(used: 48_000, limit: 250_000, unit: .tokens)),
        AgentPresence(
            AgentIdentity(id: "helper.researcher", name: "Researcher", parentID: "coordinator"),
            activity: .working("Reading the commit log"),
            detail: "frontier-large",
            contextUsage: ContextUsage(used: 201_000, limit: 250_000, unit: .tokens)
        ),
        AgentPresence(
            AgentIdentity(id: "helper.tester", name: "Tester", parentID: "coordinator"),
            activity: .failed("LLM error 503"),
            detail: "fast-small",
            contextUsage: ContextUsage(used: 29, limit: 31, unit: .toolRounds)
        ),
        AgentPresence(AgentIdentity(id: "reviewer", name: "Reviewer"), activity: .notStarted)
    ]
}
