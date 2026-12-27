import XCTest
@testable import SwiftAgent

final class SelfManagedCompactionTests: XCTestCase {
    private let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")
    private let provider = StaticAgentToolProvider(systemPrompt: "System.", tools: [])

    func testArchivesSelectedResultsAndReadsOriginalAfterResume() async throws {
        let strategy = AgentCompactionStrategy.selfManaged()
        let context = AgentContext(history: Self.history)
        let client = SelectionClient(calls: [
            Self.call("select", "archive_context", #"{"ids":["a","c"]}"#)
        ])
        let result = try await AgentLoop.runConversationalTurn(
            context: context,
            userPrompt: "Keep the middle log.",
            model: "test",
            compaction: strategy,
            connection: connection,
            llm: client,
            provider: provider
        )
        let requests = await client.requests
        XCTAssertEqual(requests.count, 2)
        let first = try XCTUnwrap(requests.first)
        let next = try XCTUnwrap(requests.last)
        XCTAssertEqual(
            first.tools?.map(\.function.name),
            ["archive_context", "search_context_history", "read_context_history"]
        )
        XCTAssertEqual(first.tools, next.tools)
        XCTAssertEqual(first.messages.first, next.messages.first)
        XCTAssertTrue(first.messages.contains { $0.content?.contains("Archive ID a") == true })
        XCTAssertEqual(next.messages.filter(ArchiveCompactor.isPointer).compactMap(\.tool_call_id), ["a", "c"])
        XCTAssertEqual(next.messages.first { $0.tool_call_id == "b" }, first.messages.first { $0.tool_call_id == "b" })
        let meter = try XCTUnwrap(next.messages.last?.content)
        XCTAssertTrue(meter.contains("turn input 900 (cached 700)"))
        XCTAssertTrue(meter.contains("$0.012"))
        XCTAssertEqual(result.context.history.prefix(Self.history.count).map { $0 }, Self.history)
        XCTAssertFalse(result.context.history.contains { $0.content?.contains("[Context |") == true })
        for request in requests {
            let metadata = try XCTUnwrap(request.metadata)
            XCTAssertEqual(metadata.conversation?.messages(in: metadata.window), request.messages)
        }

        let restored = try JSONDecoder().decode(AgentContext.self, from: JSONEncoder().encode(result.context))
        let preview = await AgentLoop.prepareRequest(
            context: restored,
            userContent: [.text("Find the seal.")],
            model: "test",
            compaction: strategy,
            connection: connection,
            provider: provider
        )
        XCTAssertTrue(preview.messages.starts(with: next.messages))
        let reader = SelectionClient(calls: [Self.call("read", "read_context_history", #"{"id":"a"}"#)])
        _ = try await AgentLoop.runConversationalTurn(
            context: restored,
            userPrompt: "Find the seal.",
            model: "test",
            compaction: strategy,
            connection: connection,
            llm: reader,
            provider: provider
        )
        let resumed = await reader.requests
        XCTAssertEqual(preview.messages, resumed.first?.messages)
        XCTAssertTrue(resumed.last?.messages.last?.content?.contains("seal-654") == true)
        XCTAssertFalse(next.messages.contains { $0.content?.contains("seal-654") == true })
        XCTAssertEqual(strategy.compact(restored.history).filter(ArchiveCompactor.isPointer).count, 2)
        XCTAssertEqual(AgentCompactionStrategy.archive().compact(restored.history), restored.history)
    }

    func testSummaryReusesTheMeteredPrefixAndKeepsOriginals() async throws {
        let strategy = AgentCompactionStrategy.selfManaged()
        let client = SelectionClient(calls: [Self.call("select", "archive_context", #"{"ids":["a"]}"#)])
        let turn = try await AgentLoop.runConversationalTurn(
            context: AgentContext(history: Self.history),
            userPrompt: "Keep going",
            model: "test",
            compaction: strategy,
            connection: connection,
            llm: client,
            provider: provider
        )
        let compacted = try await AgentLoop.compact(
            context: turn.context,
            model: "test",
            compaction: strategy,
            connection: connection,
            llm: client,
            provider: provider
        )
        let requests = await client.requests
        let lastTurn = try XCTUnwrap(requests.last { $0.metadata?.purpose == .turn })
        let summary = try XCTUnwrap(requests.last { $0.metadata?.purpose == .compaction })
        XCTAssertTrue(summary.messages.starts(with: lastTurn.messages))
        XCTAssertEqual(lastTurn.tools, summary.tools)
        XCTAssertTrue(compacted.didCompact)
        let history = ContextHistoryTools(entries: compacted.context.entries[...])
        let recovered = history.call("read_context_history", arguments: .object(["id": .string("a")]))
        XCTAssertTrue(recovered.contains("seal-654"))
    }

    func testRejectsInvalidBatchesWithoutPartialEdits() async throws {
        let client = SelectionClient(calls: [
            Self.call("bad", "archive_context", #"{"ids":["a","unknown"]}"#),
            Self.call("bad2", "archive_context", #"{"ids":["a",3]}"#)
        ])
        let result = try await AgentLoop.runConversationalTurn(
            context: AgentContext(history: Self.history),
            userPrompt: "Continue",
            model: "test",
            compaction: AgentCompactionStrategy.selfManaged(),
            connection: connection,
            llm: client,
            provider: provider
        )
        XCTAssertEqual(result.toolCalls.count, 2)
        XCTAssertTrue(result.toolCalls.allSatisfy { $0.resultSummary.hasPrefix("ERROR") })
        let requests = await client.requests
        XCTAssertFalse(requests.flatMap(\.messages).contains(where: ArchiveCompactor.isPointer))
        XCTAssertTrue(requests[2].messages.starts(with: requests[1].messages))
    }

    func testSelectionExcludesAttachmentsSkillsAndAmbiguousIDs() {
        let original = Self.log("a")
        var image = original
        image.parts?.append(.image(ChatAttachment(source: .reference("img"), mimeType: "image/png")))
        var skill = original
        skill.name = AgentSkill.loadToolName
        var short = original
        short.content = "ok"
        let args = JSONValue.object(["ids": .array([.string("a")])])
        for batch in [[image], [skill], [short], [original, original], [ArchiveCompactor.pointer(to: original)]] {
            XCTAssertTrue(ContextArchiveTool.call(args, in: batch).hasPrefix("ERROR"))
        }
    }

    func testConfigurationAndAutomaticFallback() async throws {
        let strategy = AgentCompactionStrategy.selfManaged(tokenThreshold: 500, tailTurns: 1)
        let data = try JSONEncoder().encode(strategy)
        XCTAssertEqual(try JSONDecoder().decode(AgentCompactionStrategy.self, from: data), strategy)
        XCTAssertFalse(try JSONDecoder().decode(ArchiveConfig.self, from: Data("{}".utf8)).allowsModelArchiving)
        let automated = AgentCompactionStrategy.archive(tokenThreshold: 500, tailTurns: 1)
        XCTAssertEqual(strategy.compact(Self.history), automated.compact(Self.history))
        XCTAssertTrue(strategy.compact(Self.history).contains(where: ArchiveCompactor.isPointer))
        let client = SelectionClient(calls: [])
        let result = try await strategy.prepareTurn(
            messages: Self.history,
            model: "test",
            connection: connection,
            llm: client
        )
        XCTAssertTrue(result.canonicalMessages.contains(where: LLMSummaryCompactor.isCheckpoint))
    }

    private static func call(_ id: String, _ name: String, _ arguments: String) -> ToolCall {
        ToolCall(id: id, function: FunctionCall(name: name, arguments: arguments))
    }

    private static func log(_ id: String) -> ChatMessage {
        let text = String(repeating: "line ", count: 600) + (id == "a" ? "seal-654" : id)
        return ChatMessage(role: "tool", content: text, tool_call_id: id, name: "log")
    }

    private static var history: [ChatMessage] {
        var messages = [ChatMessage(role: "user", content: "Review these logs.")]
        for id in ["a", "b", "c"] {
            messages.append(ChatMessage(role: "assistant", tool_calls: [call(id, "log", "{}")]))
            messages.append(log(id))
        }
        messages.append(ChatMessage(role: "assistant", content: "Logs reviewed."))
        return messages
    }
}

private actor SelectionClient: AgentLLMClient {
    let calls: [ToolCall]
    private(set) var requests: [ChatCompletionRequest] = []

    init(calls: [ToolCall]) {
        self.calls = calls
    }

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        let index = requests.count
        requests.append(request)
        let reply = index < calls.count
            ? ChatMessage(role: "assistant", tool_calls: [calls[index]])
            : ChatMessage(role: "assistant", content: "Finished reviewing logs.")
        return ChatCompletionResponse(
            choices: [Choice(message: reply)],
            usage: Usage(prompt_tokens: 900, completion_tokens: 12, cost: 0.012, cachedPromptTokens: 700)
        )
    }
}
