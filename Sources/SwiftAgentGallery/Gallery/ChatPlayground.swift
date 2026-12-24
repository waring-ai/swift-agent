//
//  ChatPlayground.swift
//  SwiftAgentGallery
//
//  The playground's agent: a real AgentChatSession over the real agent loop,
//  answered by a pretend model, with every request recorded for the
//  inspector beside the chat.
//

import SwiftAgent
import SwiftAgentUI
import SwiftUI

/// An interactive chat with a demo agent, and the requests it makes.
@MainActor
final class ChatPlayground: ObservableObject {
    // MARK: - Properties

    static let agent = MockAgent(
        identity: AgentIdentity(id: "playground", name: "Parser assistant"),
        sections: [GalleryFixtures.roleSection, GalleryFixtures.memorySection(), GalleryFixtures.nowSection],
        tools: GalleryFixtures.repositoryTools,
        // A small context, so a few questions fill it and the gauge can be seen to compact.
        compaction: .archive(tokenThreshold: 600),
        maxConcurrentToolCalls: 4,
        delegation: AgentDelegation()
    )

    static let suggestions = [
        "What changed in the parser recently?",
        "Read the tokenizer and its tests",
        "Why is a tokenizer test failing?",
        "Delegate a parser review",
        "Simulate an outage"
    ]

    /// Friendlier names for the fixture tools, as a host would give its own.
    static let toolTitle: @Sendable (ChatToolStep) -> String? = { step in
        switch step.name {
        case "files__read": return "Read file"
        case "git__log": return "Commit log"
        case "shell__test": return "Run tests"
        case "search__code": return "Search code"
        default: return nil
        }
    }

    let store: AgentInspectorStore
    let session: AgentChatSession
    @Published var showsInspector = false

    // MARK: - Init

    init(latency: Duration = .milliseconds(650)) {
        let store = AgentInspectorStore(capacity: 500)
        let agent = Self.agent
        self.store = store
        session = AgentChatSession(
            model: agent.model,
            connection: ScenarioRunner.connection,
            llm: store.recording(PlaygroundLLMClient(latency: latency)),
            provider: agent.provider,
            delegation: agent.delegation,
            compaction: agent.compaction,
            maxConcurrentToolCalls: agent.maxConcurrentToolCalls,
            agent: agent.identity
        )
    }

    // MARK: - Actions

    func startOver() {
        session.reset()
        store.clear()
    }
}
