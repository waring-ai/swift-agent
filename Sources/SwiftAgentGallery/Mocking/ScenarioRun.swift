//
//  ScenarioRun.swift
//  SwiftAgentGallery
//
//  What running a scenario left behind: each agent's conversation, and the
//  turns that failed. The requests themselves are in the inspector store the
//  run recorded into.
//

import SwiftAgent

/// The outcome of running a `MockScenario`, so far or in full.
struct ScenarioRun: Sendable {
    /// One agent's conversation as its latest step left it.
    struct Conversation: Identifiable, Sendable {
        let agent: AgentIdentity
        var context: AgentContext

        var id: String { agent.id }
    }

    /// A step that threw: the turn's entries are lost, as they are when a real turn throws.
    struct Failure: Identifiable, Sendable {
        let step: Int
        let agent: AgentIdentity
        let message: String

        var id: Int { step }
    }

    var conversations: [Conversation] = []
    var failures: [Failure] = []
    var isFinished = false

    /// `agent`'s conversation, empty before its first step.
    func context(for agent: AgentIdentity) -> AgentContext {
        conversations.first { $0.agent.id == agent.id }?.context ?? AgentContext()
    }

    mutating func setContext(_ context: AgentContext, for agent: AgentIdentity) {
        if let index = conversations.firstIndex(where: { $0.agent.id == agent.id }) {
            conversations[index].context = context
        } else {
            conversations.append(Conversation(agent: agent, context: context))
        }
    }
}
