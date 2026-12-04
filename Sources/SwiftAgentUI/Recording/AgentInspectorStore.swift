//
//  AgentInspectorStore.swift
//  SwiftAgentUI
//
//  The requests an app's agents made, kept for inspecting them live. Wrap
//  the app's LLM client with `recording(_:)` and pass the wrapper to the
//  agent loop: every request, compaction included, lands here with the
//  context and window its metadata describes.
//

import Foundation
import SwiftAgent

/// Requests recorded from agent loops, newest last, for `LiveAgentInspector`.
@MainActor
public final class AgentInspectorStore: ObservableObject {
    // MARK: - Properties

    /// The recorded requests, oldest first, at most `capacity` of them.
    @Published public private(set) var exchanges: [RecordedExchange] = []
    /// How many requests to keep; the oldest go first.
    public var capacity: Int {
        didSet { trim() }
    }

    // MARK: - Init

    public init(capacity: Int = 200, exchanges: [RecordedExchange] = []) {
        self.capacity = max(1, capacity)
        self.exchanges = exchanges
        trim()
    }

    // MARK: - Reading

    /// The agents that made the recorded requests, in order of their first request.
    public var agents: [AgentIdentity] {
        var seen: Set<String> = []
        return exchanges.compactMap(\.metadata?.agent).filter { seen.insert($0.id).inserted }
    }

    /// The requests `agentID`'s agent made; every request when nil.
    public func exchanges(forAgent agentID: String?) -> [RecordedExchange] {
        guard let agentID else { return exchanges }
        return exchanges.filter { $0.metadata?.agent?.id == agentID }
    }

    /// The conversation as of the latest turn request that carried one, from `agentID`'s agent when given.
    public func latestContext(forAgent agentID: String? = nil) -> AgentContext? {
        exchanges(forAgent: agentID).last { $0.metadata?.conversation != nil }?.metadata?.conversation
    }

    // MARK: - Recording

    /// A client that sends requests through `client` and records each one here.
    public nonisolated func recording(_ client: any AgentLLMClient) -> RecordingLLMClient {
        RecordingLLMClient(base: client, store: self)
    }

    /// Records `request` as started, returning the id its outcome is recorded under.
    @discardableResult
    public func begin(_ request: ChatCompletionRequest) -> UUID {
        let exchange = RecordedExchange(request: request)
        exchanges.append(exchange)
        trim()
        return exchange.id
    }

    /// Records the request `id` names as answered with `response`.
    public func complete(_ id: UUID, with response: ChatCompletionResponse) {
        finish(id, outcome: .completed(response))
    }

    /// Records the request `id` names as failed with `error`.
    public func fail(_ id: UUID, with error: any Error) {
        finish(id, outcome: .failed(String(describing: error)))
    }

    /// Forgets every recorded request.
    public func clear() {
        exchanges.removeAll()
    }

    // MARK: - Helpers

    private func finish(_ id: UUID, outcome: RecordedExchange.Outcome) {
        guard let index = exchanges.firstIndex(where: { $0.id == id }) else { return }
        exchanges[index].finishedAt = Date()
        exchanges[index].outcome = outcome
    }

    private func trim() {
        if exchanges.count > capacity {
            exchanges.removeFirst(exchanges.count - capacity)
        }
    }
}
