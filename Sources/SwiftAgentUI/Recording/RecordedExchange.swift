//
//  RecordedExchange.swift
//  SwiftAgentUI
//
//  One request an agent made and what came of it, as `RecordingLLMClient`
//  saw it. The connection it was sent over isn't kept: it holds the API key.
//

import Foundation
import SwiftAgent

/// One LLM request and its outcome.
public struct RecordedExchange: Sendable, Identifiable {
    /// How a request ended, or that it hasn't yet.
    public enum Outcome: Sendable {
        case pending
        case completed(ChatCompletionResponse)
        case failed(String)
    }

    public let id: UUID
    public let request: ChatCompletionRequest
    public let startedAt: Date
    public internal(set) var finishedAt: Date?
    public internal(set) var outcome: Outcome

    public init(
        id: UUID = UUID(),
        request: ChatCompletionRequest,
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        outcome: Outcome = .pending
    ) {
        self.id = id
        self.request = request
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.outcome = outcome
    }

    /// Who made the request and why, when the agent loop said.
    public var metadata: AgentRequestMetadata? { request.metadata }

    /// The response, when the request completed.
    public var response: ChatCompletionResponse? {
        if case .completed(let response) = outcome { return response }
        return nil
    }

    /// Why the request failed, when it did.
    public var failure: String? {
        if case .failed(let reason) = outcome { return reason }
        return nil
    }

    public var isPending: Bool {
        if case .pending = outcome { return true }
        return false
    }

    /// How long the request took, once it ended.
    public var duration: TimeInterval? { finishedAt.map { $0.timeIntervalSince(startedAt) } }

    /// A one-line name for the request: the agent, the purpose, and the round.
    public var title: String {
        let agent = metadata?.agent?.name ?? request.model
        let purpose = metadata?.purpose == .compaction ? "compaction" : "round \(metadata?.round ?? 0)"
        return "\(agent) · \(purpose)"
    }
}
