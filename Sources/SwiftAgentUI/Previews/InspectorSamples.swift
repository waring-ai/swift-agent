//
//  InspectorSamples.swift
//  SwiftAgentUI
//
//  A small, deterministic agent for previews: a prompt with a template and
//  an out-of-order section, a conversation with tool calls, a compacted
//  turn and an attachment, and the requests it made.
//

import Foundation
import SwiftAgent

enum InspectorSamples {
    static let agent = AgentIdentity(id: "card-42", name: "Research agent")

    static let contextUsage = ContextUsage(used: 105_000, limit: 250_000, unit: .tokens)

    static let context: AgentContext = {
        var context = AgentContext(id: "conversation-1", sections: sections, entries: [])

        context.append(ChatMessage(role: "user", content: "What changed in the parser last week?"), turnID: "turn-a", round: 1)
        context.append(ChatMessage(role: "assistant", tool_calls: [call("c1", "git__log", #"{"path":"Sources/Parser","since":"7d"}"#)]),
                       turnID: "turn-a", round: 1)
        context.append(ChatMessage(role: "tool", content: String(repeating: "commit 1f2e3d Tighten token rules\n", count: 40),
                                   tool_call_id: "c1", name: "git__log"), turnID: "turn-a", round: 2)
        context.append(ChatMessage(role: "assistant", content: "Three commits tightened the tokenizer rules."),
                       turnID: "turn-a", round: 2)
        let summary = ChatMessage(role: "user", content: """
            \(LLMSummaryCompactor.checkpointHeader)
            The person asked what changed in the parser; three commits tightened tokenizer rules.
            """)
        context.applyCompaction([summary], turnID: "turn-b", round: 1)

        context.append(ChatMessage(role: "user", content: "Show me the tokenizer and its tests."), turnID: "turn-b", round: 1)
        context.append(ChatMessage(role: "assistant", content: "Reading both.", tool_calls: [
            call("c2", "files__read", #"{"path":"Sources/Parser/Tokenizer.swift"}"#),
            call("c3", "files__read", #"{"path":"Tests/ParserTests/TokenizerTests.swift"}"#)
        ]), turnID: "turn-b", round: 1)
        context.append(ChatMessage(role: "tool", content: tokenizerSource, tool_call_id: "c2", name: "files__read"),
                       turnID: "turn-b", round: 2)
        context.append(ChatMessage(role: "tool", content: "final class TokenizerTests: XCTestCase { … }",
                                   tool_call_id: "c3", name: "files__read"), turnID: "turn-b", round: 2)
        context.append(ChatMessage(role: "assistant", content: "The tokenizer splits on whitespace and punctuation."),
                       turnID: "turn-b", round: 2)
        context.append(
            ChatMessage(role: "user", content: "[Update] The branch was rebased onto main."),
            turnID: "turn-c",
            round: 1,
            section: ContextSection(id: "update.rebase", kind: .update, title: "Branch rebased", text: "rebased")
        )
        context.append(ChatMessage(role: "user", parts: [
            .text("Does this screenshot match the failure?"),
            .image(.reference("asset-7", mimeType: "image/png", name: "failure.png"))
        ]), turnID: "turn-c", round: 1)
        context.append(ChatMessage(role: "assistant", content: "Yes: the trailing quote is left unclosed."),
                       turnID: "turn-c", round: 1)
        return context
    }()

    static let exchanges: [RecordedExchange] = {
        let started = Date(timeIntervalSinceReferenceDate: 820_000_000)
        let compaction = RecordedExchange(
            request: ChatCompletionRequest(
                model: "summarizer-small",
                messages: [ChatMessage(role: "user", content: "Summarize the conversation so far.")],
                metadata: AgentRequestMetadata(agent: agent, turnID: "turn-b", round: 1, purpose: .compaction)
            ),
            startedAt: started,
            finishedAt: started.addingTimeInterval(2.4),
            outcome: .failed("LLM error 429: rate limited")
        )
        let turn = RecordedExchange(
            request: turnRequest,
            startedAt: started.addingTimeInterval(30),
            finishedAt: started.addingTimeInterval(33.1),
            outcome: .completed(ChatCompletionResponse(
                choices: [Choice(message: ChatMessage(role: "assistant", content: "Yes: the trailing quote is left unclosed."),
                                 finish_reason: "stop")],
                usage: Usage(prompt_tokens: 3_412, completion_tokens: 18, cost: 0.0042, cachedPromptTokens: 2_048)
            ))
        )
        let pending = RecordedExchange(
            request: ChatCompletionRequest(model: "frontier-large", messages: turnRequest.messages,
                                           metadata: AgentRequestMetadata(agent: agent, turnID: "turn-d", round: 1)),
            startedAt: started.addingTimeInterval(60)
        )
        return [compaction, turn, pending]
    }()

    // MARK: - Parts

    private static let sections: [ContextSection] = [
        ContextSection(id: "research.role", kind: .instructions, title: "Role", stability: .fixed,
                       text: "You are a research agent. Answer from the repository, citing files."),
        ContextSection(
            id: "research.memories",
            kind: .memory,
            title: "Memories",
            stability: .session,
            template: PromptTemplate(key: "research.memories", version: "3",
                                     text: "What you know about {project}:\n{memories}"),
            parameters: [
                .text("project", "swift-parser"),
                .list("memories", ["- Tokenizer rules live in Tokenizer.swift", "- Tests use XCTest"]),
                .text("owner", "unused on purpose")
            ]
        ),
        ContextSection(id: "research.now", kind: .state, title: "Now", stability: .turn,
                       text: "Branch: parser-fixes. Open files: Tokenizer.swift."),
        ContextSection(id: "skills", kind: .skills, title: "Skills", stability: .session,
                       text: AgentSkill.systemPromptSection(for: [
                           AgentSkill(id: "git-history", name: "Reading history", description: "Find why code changed.",
                                      instructions: "")
                       ]))
    ]

    private static var turnRequest: ChatCompletionRequest {
        let (system, segments) = context.rendered(message: 0)
        let active = context.entries.filter(\.isActive)
        var messages = [ChatMessage(role: "system", content: system)]
        var window = ContextWindow()
        for entry in active {
            var projection: ChatMessage?
            if entry.message.tool_call_id == "c2", let content = entry.message.content {
                var masked = entry.message
                masked.content = ObservationMaskingCompactor.placeholder(for: content)
                projection = masked
            }
            window.slots.append(.init(message: messages.count, entryID: entry.id, projection: projection))
            messages.append(projection ?? entry.message)
        }
        let readTool = ChatTool(function: FunctionDef(
            name: "files__read",
            description: "Reads a file from the repository.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object(["path": .object(["type": .string("string")])]),
                "required": .array([.string("path")])
            ])
        ))
        return ChatCompletionRequest(
            model: "frontier-large",
            messages: messages,
            tools: [readTool],
            metadata: AgentRequestMetadata(
                agent: agent,
                turnID: "turn-c",
                round: 1,
                context: ContextManifest(segments: segments),
                conversation: context,
                window: window,
                contextUsage: contextUsage
            )
        )
    }

    private static func call(_ id: String, _ name: String, _ arguments: String) -> ToolCall {
        ToolCall(id: id, function: FunctionCall(name: name, arguments: arguments))
    }

    private static let tokenizerSource = """
        struct Tokenizer {
            func tokens(in text: String) -> [Token] {
                text.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).map(Token.init)
            }
        }
        """
}
