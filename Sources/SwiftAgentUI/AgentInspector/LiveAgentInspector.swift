//
//  LiveAgentInspector.swift
//  SwiftAgentUI
//
//  The inspector following an `AgentInspectorStore` as agents run: the
//  latest conversation a request carried, and every request recorded, for
//  one agent at a time when several share the store.
//

import SwiftAgent
import SwiftUI

/// An `AgentInspector` that updates as requests are recorded into `store`.
public struct LiveAgentInspector: View {
    @ObservedObject private var store: AgentInspectorStore
    private let tabs: [AgentInspectorTab]

    @State private var agentID: String?

    public init(store: AgentInspectorStore, tabs: [AgentInspectorTab] = AgentInspectorTab.allCases) {
        self.store = store
        self.tabs = tabs
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if store.exchanges.isEmpty {
                InspectorEmptyState(
                    title: "Waiting for requests",
                    systemImage: "dot.radiowaves.left.and.right",
                    message: "Requests appear here as agents send them through the store's recording client."
                )
            } else {
                AgentInspector(
                    context: store.latestContext(forAgent: agentID) ?? AgentContext(),
                    exchanges: store.exchanges(forAgent: agentID),
                    tabs: tabs
                )
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if store.agents.count > 1 {
                Picker("Agent", selection: $agentID) {
                    Text("All agents").tag(String?.none)
                    ForEach(store.agents, id: \.id) { agent in
                        Text(agent.name).tag(Optional(agent.id))
                    }
                }
                .fixedSize()
            } else if let agent = store.agents.first {
                Label(agent.name, systemImage: "person.crop.circle")
                    .font(.headline)
            }
            Spacer()
            Text("\(store.exchanges.count) requests")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Clear", role: .destructive) {
                store.clear()
            }
            .disabled(store.exchanges.isEmpty)
        }
        .padding(8)
    }
}

// MARK: - Previews

#Preview("Live") {
    LiveAgentInspector(store: AgentInspectorStore(exchanges: InspectorSamples.exchanges))
        .frame(width: 1_000, height: 720)
}
