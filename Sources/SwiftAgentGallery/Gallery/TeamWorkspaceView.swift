//
//  TeamWorkspaceView.swift
//  SwiftAgentGallery
//
//  SwiftAgentUI's floating panels as an app with several agents would use
//  them: a map of the team as the canvas, the roster over its leading edge,
//  the selected agent's conversation over its trailing edge, and the replay
//  bar along the bottom.
//

import SwiftAgentUI
import SwiftUI

/// The team workspace page.
struct TeamWorkspaceView: View {
    @ObservedObject var workspace: TeamWorkspace

    @State private var showsRoster = true
    @State private var selectedAgent: String? = "coordinator"
    /// The agent the trailing panel shows, kept while it slides away after the selection clears.
    @State private var shownAgent: String? = "coordinator"

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            FloatingPanelLayout(isShowingLeading: $showsRoster, isShowingTrailing: showsConversation) {
                AgentTeamMap(agents: workspace.agents, selection: $selectedAgent)
                    .background(Color(nsColor: .underPageBackgroundColor))
                    .overlay(alignment: .topLeading) {
                        TeamCaption(title: workspace.scenario.title, status: workspace.status, isWorking: workspace.isRunning)
                    }
            } leading: {
                AgentRoster("Team", agents: workspace.agents, selection: $selectedAgent)
            } trailing: {
                conversation
            } bottom: {
                ReplayBar(replay: workspace.replay) {
                    Button {
                        workspace.run()
                    } label: {
                        Label("Run Again", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .disabled(workspace.isRunning)
                }
            }
        }
        .onAppear { workspace.startIfNeeded() }
        .onChange(of: selectedAgent) { agent in
            if let agent { shownAgent = agent }
        }
    }

    // MARK: - Parts

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "rectangle.3.group")
                .font(.title)
                .foregroundStyle(.tint)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text("Team workspace")
                    .font(.title2.weight(.semibold))
                Text("""
                    FloatingPanelLayout over AgentTeamMap, with AgentRoster, AgentConversationPanel and ReplayBar. \
                    Pick an agent, pause while the team works, scrub back, or narrow the window.
                    """)
                    .foregroundStyle(.secondary)
                    .lineLimit(1...3)
            }
            Spacer(minLength: 12)
            Toggle(isOn: $showsRoster) {
                Label("Team", systemImage: "sidebar.left")
            }
            .toggleStyle(.button)
            .help("Show the team's roster over the leading edge.")
        }
        .padding(12)
    }

    @ViewBuilder
    private var conversation: some View {
        if let id = shownAgent, let agent = workspace.agents.first(where: { $0.id == id }) {
            AgentConversationPanel(
                agent: agent,
                entries: workspace.replay.entries(for: id),
                agents: workspace.agents,
                selection: $selectedAgent,
                emptyText: "\(agent.name) hasn't had a turn by this point."
            )
        }
    }

    private var showsConversation: Binding<Bool> {
        Binding(get: { selectedAgent != nil }, set: { if !$0 { selectedAgent = nil } })
    }
}

/// What the canvas shows and where the team is, kept clear of the leading panel.
private struct TeamCaption: View {
    let title: String
    let status: String
    let isWorking: Bool

    @Environment(\.floatingPanelInsets) private var insets

    var body: some View {
        FloatingCaption {
            HStack(spacing: 6) {
                Image(systemName: "person.3")
                Text(title)
                Text("·")
                Text(status)
                    .foregroundStyle(isWorking ? Color.blue : Color.secondary)
            }
        }
        .padding(.leading, insets.leading + FloatingPanelMetrics.margin)
        .padding(.trailing, insets.trailing + FloatingPanelMetrics.margin)
        .padding(.top, FloatingPanelMetrics.margin)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: insets.leading)
    }
}

// MARK: - Previews

#Preview("Team workspace") {
    TeamWorkspaceView(workspace: TeamWorkspace(latency: .milliseconds(400)))
        .frame(width: 1_200, height: 760)
}
