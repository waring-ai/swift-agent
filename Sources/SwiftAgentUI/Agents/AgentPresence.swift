//
//  AgentPresence.swift
//  SwiftAgentUI
//
//  One agent as the multi-agent views show it: who it is, what it is doing
//  and a line about it, such as its model.
//

import SwiftAgent

/// An agent, what it is doing, and a short detail such as its model, for rosters, maps and panel headers.
public struct AgentPresence: Identifiable, Sendable, Equatable {
    public var identity: AgentIdentity
    public var activity: AgentActivity
    public var detail: String?

    public init(_ identity: AgentIdentity, activity: AgentActivity = .idle, detail: String? = nil) {
        self.identity = identity
        self.activity = activity
        self.detail = detail
    }

    public var id: String { identity.id }
    public var name: String { identity.name }

    // MARK: - Hierarchy

    /// `agents` in tree order, each with its depth: roots first, each followed by the agents whose `parentID` names
    /// it. An agent whose parent is not listed is a root. Order among siblings is kept.
    static func tree(_ agents: [AgentPresence]) -> [(agent: AgentPresence, depth: Int)] {
        let ids = Set(agents.map(\.id))
        var children: [String: [AgentPresence]] = [:]
        var roots: [AgentPresence] = []
        for agent in agents {
            if let parent = agent.identity.parentID, ids.contains(parent), parent != agent.id {
                children[parent, default: []].append(agent)
            } else {
                roots.append(agent)
            }
        }
        var ordered: [(AgentPresence, Int)] = []
        var visited: Set<String> = []
        func visit(_ agent: AgentPresence, depth: Int) {
            guard visited.insert(agent.id).inserted else { return }
            ordered.append((agent, depth))
            for child in children[agent.id] ?? [] {
                visit(child, depth: depth + 1)
            }
        }
        roots.forEach { visit($0, depth: 0) }
        // Agents in a parent cycle have no root; list them rather than lose them.
        agents.filter { !visited.contains($0.id) }.forEach { visit($0, depth: 0) }
        return ordered
    }
}
