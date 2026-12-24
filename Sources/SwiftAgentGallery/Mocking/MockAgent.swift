//
//  MockAgent.swift
//  SwiftAgentGallery
//
//  Everything about one mocked agent that stays the same across its turns:
//  who it is, its prompt sections, its tools and skills, and how it compacts.
//

import SwiftAgent

/// One agent of a scenario.
struct MockAgent: Sendable {
    let identity: AgentIdentity
    var model = "frontier-large"
    var sections: [ContextSection]
    var tools: [MockTool] = []
    var skills: [AgentSkill] = []
    var compaction: AgentCompactionStrategy = .archive()
    var maxConcurrentToolCalls = 1
    var delegation: AgentDelegation?
    /// What the model answers each helper's rounds with, by the helper's agent id.
    var helperReplies: [String: [MockReply]] = [:]

    /// The provider the loop asks for this agent's prompt, tools and skills each round.
    var provider: StaticAgentToolProvider {
        StaticAgentToolProvider(context: AgentContext(sections), tools: tools, skills: skills)
    }
}
