//
//  AgentContext+Turns.swift
//  SwiftAgent
//
//  What the agent loop adds to a conversation as a turn runs, including what
//  lets a turn that was stopped, or a reply that was cut off, be carried on.
//

import Foundation

extension AgentContext {
    /// Answers a tool call the turn was stopped during. The tool may have been running, so it claims neither way.
    static let interruptedToolResult =
        "ERROR: The turn was stopped before this tool finished. It may or may not have taken effect."

    /// Follows a reply the output limit cut off, so the next round goes on with it.
    static let continuationNotice =
        "[Your reply was cut off by the output limit. Continue exactly where it stopped, without repeating any of it.]"

    /// Whether the conversation ends with something the model has yet to respond to.
    private var awaitsReply: Bool {
        guard let last = entries.last(where: \.isActive) else { return false }
        return last.message.role == "user" || last.message.role == "tool"
    }

    /// Starts a turn with `userContent`. When that is empty and the conversation still awaits a reply, nothing is
    /// added and the turn carries on from there.
    mutating func beginTurn(with userContent: [ChatContentPart], turnID: String) {
        answerPendingToolCalls()
        if userContent.isEmpty, awaitsReply { return }
        append(ChatMessage(role: "user", parts: userContent), turnID: turnID, round: 1)
    }

    /// Adds the results of `calls`, as far as `outcomes` goes.
    mutating func append(
        _ outcomes: [AgentLoop.ToolCallOutcome],
        answering calls: [ToolCall],
        turnID: String,
        round: Int
    ) {
        for (call, outcome) in zip(calls, outcomes) {
            append(
                ChatMessage(
                    role: "tool",
                    parts: outcome.result.messageParts,
                    tool_call_id: call.id,
                    name: call.function.name
                ),
                turnID: turnID,
                round: round,
                delegation: outcome.delegation.isEmpty ? nil : outcome.delegation
            )
        }
    }

    /// Adds a reply the output limit cut off, and the request to go on with it.
    mutating func appendCutOffReply(_ text: String, turnID: String, round: Int) {
        append(ChatMessage(role: "assistant", content: text), turnID: turnID, round: round)
        append(
            ChatMessage(role: "user", content: Self.continuationNotice),
            turnID: turnID,
            round: round,
            section: ContextSection(
                id: "reply.continuation",
                kind: .update,
                title: "Reply continued",
                text: Self.continuationNotice
            )
        )
    }
}
