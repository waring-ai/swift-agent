//
//  ScriptedLLMClient.swift
//  SwiftAgentGallery
//
//  An `AgentLLMClient` that answers from a script instead of a network. Turn
//  requests take the next scripted reply; compaction requests get a summary
//  of their own, so a script never has to predict when compaction runs.
//  Usage is estimated from the request, with the prefix it shares with the
//  previous request counted as served from the prompt cache.
//

import Foundation
import SwiftAgent

/// Replies to requests from a queue of `MockReply` values.
actor ScriptedLLMClient: AgentLLMClient {
    // MARK: - Properties

    /// What a turn request gets once the script has run out, so a short script ends its turn instead of hanging.
    static let exhaustedReply = "(The script has no more replies.)"

    private let latency: Duration
    private var replies: [MockReply] = []
    private var callCount = 0
    private var previousMessages: [ChatMessage] = []

    // MARK: - Init

    /// `latency` is how long each request takes, so a replay can show requests while they are pending.
    init(latency: Duration = .zero) {
        self.latency = latency
    }

    // MARK: - Scripting

    /// Replaces the queue of replies the next turn requests take.
    func load(_ replies: [MockReply]) {
        self.replies = replies
    }

    // MARK: - AgentLLMClient

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        if latency > .zero {
            try await Task.sleep(for: latency)
        }
        if request.metadata?.purpose == .compaction {
            return respond(to: request, with: ChatMessage(role: "assistant", content: Self.summary(of: request)))
        }
        guard !replies.isEmpty else {
            return respond(to: request, with: ChatMessage(role: "assistant", content: Self.exhaustedReply))
        }
        switch replies.removeFirst() {
        case .text(let text):
            return respond(to: request, with: ChatMessage(role: "assistant", content: text), finishReason: "stop")
        case .tools(let calls, let text):
            let toolCalls = calls.map { call -> ToolCall in
                callCount += 1
                return ToolCall(id: "call_\(callCount)", function: FunctionCall(name: call.name, arguments: call.arguments))
            }
            let message = ChatMessage(role: "assistant", content: text, tool_calls: toolCalls)
            return respond(to: request, with: message, finishReason: "tool_calls")
        case .failure(let error):
            throw error
        }
    }

    // MARK: - Helpers

    private func respond(
        to request: ChatCompletionRequest,
        with message: ChatMessage,
        finishReason: String? = nil
    ) -> ChatCompletionResponse {
        ChatCompletionResponse(
            choices: [Choice(message: message, finish_reason: finishReason)],
            usage: usage(for: request, reply: message)
        )
    }

    /// Prompt tokens are UTF-8 bytes / 4 of the tools and messages; the leading messages unchanged since the
    /// previous request count as cached, as a provider's prompt cache would serve them.
    private func usage(for request: ChatCompletionRequest, reply: ChatMessage) -> Usage {
        let toolBytes = Self.encodedSize(request.tools)
        let messageBytes = request.messages.map { Self.encodedSize($0) }
        let shared = zip(request.messages, previousMessages).prefix { $0 == $1 }.count
        previousMessages = request.messages

        let promptTokens = (toolBytes + messageBytes.reduce(0, +)) / 4
        let cachedTokens = shared > 0 ? (toolBytes + messageBytes.prefix(shared).reduce(0, +)) / 4 : 0
        let completionTokens = max(1, Self.encodedSize(reply) / 4)
        let uncached = Double(promptTokens - cachedTokens)
        let cost = (uncached * 3 + Double(cachedTokens) * 0.3 + Double(completionTokens) * 15) / 1_000_000
        return Usage(
            prompt_tokens: promptTokens,
            completion_tokens: completionTokens,
            total_tokens: promptTokens + completionTokens,
            cost: cost,
            cachedPromptTokens: cachedTokens
        )
    }

    private static func summary(of request: ChatCompletionRequest) -> String {
        let turns = request.messages.filter { $0.role == "user" }.count
        let tools = request.messages.filter { $0.role == "tool" }.count
        return """
            The person and the agent exchanged \(turns) messages and the agent made \(tools) tool calls. \
            Findings so far are kept in the conversation's tail; earlier tool output is no longer needed verbatim.
            """
    }

    private static func encodedSize<Value: Encodable>(_ value: Value) -> Int {
        (try? JSONEncoder().encode(value).count) ?? 0
    }
}
