//
//  AgentMetadata.swift
//  SwiftAgent
//
//  Who is asking, and why: the attribution an agent loop puts on each LLM
//  request so a client that can carry it (such as Agent Portal's) can track
//  requests per agent, per turn, and tell compaction apart from turn work.
//

import Foundation

/// An agent as hosts name it. `id` is stable across turns and app launches
/// (a card id, a persona), so analytics can follow one agent over time;
/// `name` is what people see. `parentID` names the agent that spawned this
/// one, for sub-agents.
public struct AgentIdentity: Sendable, Equatable, Hashable, Codable {
    public var id: String
    public var name: String
    public var parentID: String?

    public init(id: String, name: String, parentID: String? = nil) {
        self.id = id
        self.name = name
        self.parentID = parentID
    }
}

/// Why an agent made a request.
public enum AgentRequestPurpose: String, Sendable, Equatable, Codable {
    /// A model round of the agent's own turn: reasoning and tool calls.
    case turn
    /// Context compaction, such as an LLM summary of older history.
    case compaction
}

/// Attribution for one request. `turnID` is shared by every request of one
/// `AgentLoop.runConversationalTurn` call, including its compaction calls;
/// `round` counts the turn's model rounds from 1. `context` describes the
/// sections the request's messages were built from (see `AgentContext`).
/// Turn requests also carry the whole `conversation` as of the request,
/// summarized entries included, `window`, which of its entries the request's
/// messages are, and `contextUsage`, how full that conversation is.
public struct AgentRequestMetadata: Sendable, Equatable, Codable {
    public var agent: AgentIdentity?
    public var turnID: String?
    public var round: Int?
    public var purpose: AgentRequestPurpose
    public var context: ContextManifest?
    public var conversation: AgentContext?
    public var window: ContextWindow?
    /// How far the conversation has grown towards its next compaction; nil when its strategy has no such point.
    public var contextUsage: ContextUsage?

    public init(agent: AgentIdentity? = nil, turnID: String? = nil, round: Int? = nil,
                purpose: AgentRequestPurpose = .turn, context: ContextManifest? = nil,
                conversation: AgentContext? = nil, window: ContextWindow? = nil,
                contextUsage: ContextUsage? = nil) {
        self.agent = agent
        self.turnID = turnID
        self.round = round
        self.purpose = purpose
        self.context = context
        self.conversation = conversation
        self.window = window
        self.contextUsage = contextUsage
    }
}

/// Stamps requests with the agent, turn and round they serve where they don't
/// name them yet, so calls a compactor makes on the loop's behalf are
/// attributed to the turn they serve. A request that describes itself, as an
/// in-conversation summary describes its conversation, keeps that.
struct AttributingLLMClient: AgentLLMClient {
    let base: any AgentLLMClient
    let metadata: AgentRequestMetadata
    var retryPolicy: LLMRetryPolicy = .none

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        var request = request
        if var own = request.metadata {
            own.agent = own.agent ?? metadata.agent
            own.turnID = own.turnID ?? metadata.turnID
            own.round = own.round ?? metadata.round
            request.metadata = own
        } else {
            request.metadata = metadata
        }
        return try await base.complete(request, connection: connection, retryPolicy: retryPolicy)
    }
}
