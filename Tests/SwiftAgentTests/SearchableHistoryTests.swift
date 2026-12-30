import XCTest
@testable import SwiftAgent

final class SearchableHistoryTests: XCTestCase {
    func testArchiveSearchesAndReadsPreloadedEntriesBeforeCompaction() async throws {
        let client = HistoryClient()
        let entry = ContextEntry(
            message: ChatMessage(role: "tool", content: "Dock seven", tool_call_id: "lookup", name: "lookup_delivery"),
            state: .summarized(by: nil)
        )
        let result = try await AgentLoop.runConversationalTurn(
            context: AgentContext(id: "seeded", entries: [entry]),
            userPrompt: "Which dock?",
            model: "test",
            compaction: ArchiveCompactor(),
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: client,
            provider: StaticAgentToolProvider(systemPrompt: "", tools: [])
        )

        let requests = await client.requests
        XCTAssertEqual(requests.first?.messages.map(\.content), ["Which dock?"])
        XCTAssertEqual(requests.first?.tools, ContextHistoryTools.definitions.map(\.chatTool))
        XCTAssertTrue(result.toolCalls.first?.resultSummary.contains("[0] tool") == true)
        XCTAssertTrue(result.toolCalls.last?.resultSummary.contains("Dock seven") == true)
    }

    func testReadsArchivedResultAfterContextRestoration() async throws {
        let client = HistoryClient()
        let strategy = AgentCompactionStrategy.searchableHistory(tailTurns: 1)
        let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")
        let provider = StaticAgentToolProvider(systemPrompt: "", tools: [])
        let original = AgentContext(history: [
            ChatMessage(role: "user", content: "Look up the delivery"),
            ChatMessage(role: "assistant", tool_calls: [
                ToolCall(id: "lookup", function: FunctionCall(name: "lookup_delivery", arguments: "{}"))
            ]),
            ChatMessage(role: "tool", content: "Dock seven", tool_call_id: "lookup", name: "lookup_delivery"),
            ChatMessage(role: "assistant", content: "Found it"),
            ChatMessage(role: "user", content: "Thank you")
        ])
        let folded = try await AgentLoop.compact(
            context: original, model: "test", compaction: strategy, connection: connection, llm: client
        )
        XCTAssertTrue(folded.didCompact)
        XCTAssertEqual(folded.context.history, [original.history.last!])
        let restored = try JSONDecoder().decode(AgentContext.self, from: JSONEncoder().encode(folded.context))
        let result = try await AgentLoop.runConversationalTurn(
            context: restored, userPrompt: "Which dock?", model: "test", compaction: strategy,
            connection: connection, llm: client, provider: provider
        )
        let requests = await client.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests.first?.messages.map(\.content), ["Which dock?"])
        XCTAssertTrue(result.toolCalls.first?.resultSummary.contains("[2] tool") == true)
        XCTAssertTrue(result.toolCalls.last?.resultSummary.contains("Dock seven") == true)
        XCTAssertEqual(result.context.entries.prefix(5).map(\.message), original.history)
    }

    func testRepeatedCompactionKeepsOriginalIDsAndNewestDuplicateTurns() async throws {
        let client = HistoryClient()
        let strategy = AgentCompactionStrategy.searchableHistory(tailTurns: 2)
        let connection = LLMSnapshot(baseURL: "", apiKey: "")
        let prompt = ChatMessage(role: "user", content: "Continue")
        let answer = ChatMessage(role: "assistant", content: "Done")
        var context = AgentContext()
        var ids: [String] = []
        for turn in 1...32 {
            ids.append(context.append(prompt).id)
            ids.append(context.append(answer).id)
            let result = try await AgentLoop.compact(
                context: context, model: "test", compaction: strategy, connection: connection, llm: client
            )
            XCTAssertEqual(result.didCompact, turn > 2)
            XCTAssertEqual(result.context.entries.map(\.id), ids)
            XCTAssertEqual(result.context.entries.filter(\.isActive).map(\.id), Array(ids.suffix(4)))
            let repeated = try await AgentLoop.compact(
                context: result.context, model: "test", compaction: strategy, connection: connection, llm: client
            )
            XCTAssertFalse(repeated.didCompact)
            XCTAssertEqual(repeated.context, result.context)
            context = try JSONDecoder().decode(AgentContext.self, from: JSONEncoder().encode(repeated.context))
        }

        let preview = await AgentLoop.prepareRequest(
            context: context, userContent: [.text("Continue")], model: "test", compaction: strategy,
            connection: connection, provider: StaticAgentToolProvider(systemPrompt: "Instructions", tools: [])
        )
        let metadata = try XCTUnwrap(preview.metadata)
        let conversation = try XCTUnwrap(metadata.conversation)
        let slots = try XCTUnwrap(metadata.window).slots
        XCTAssertEqual(slots.map(\.entryID), conversation.entries.suffix(3).map(\.id))
        XCTAssertEqual(conversation.messages(in: metadata.window), preview.messages)
        let requests = await client.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testLargePlainHistoryPreservesCanonicalMessagesAndProjectsWholeToolExchanges() async throws {
        let client = HistoryClient()
        let connection = LLMSnapshot(baseURL: "", apiKey: "")
        var turns: [[ChatMessage]] = []
        for turn in 0..<1024 {
            let calls = ["left", "right"].map {
                ToolCall(id: "\(turn)-\($0)", function: FunctionCall(name: $0, arguments: "{}"))
            }
            turns.append([
                ChatMessage(role: "user", content: "Inspect \(turn)"),
                ChatMessage(role: "assistant", tool_calls: calls),
                ChatMessage(role: "tool", content: "Left", tool_call_id: calls[0].id),
                ChatMessage(role: "tool", content: "Right", tool_call_id: calls[1].id),
                ChatMessage(role: "assistant", content: "Done")
            ])
        }
        let history = turns.flatMap { $0 }
        for tail in [Int.min, 0, 1, 3, 1024, Int.max] {
            let result = try await AgentLoop.compact(
                history: history, model: "test", compaction: AgentCompactionStrategy.searchableHistory(tailTurns: tail),
                connection: connection, llm: client
            )
            XCTAssertEqual(result.canonicalMessages, history)
            XCTAssertEqual(result.requestMessages, turns.suffix(max(1, tail)).flatMap { $0 })
            XCTAssertEqual(result.spend, .zero)
        }
        let requests = await client.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testPagesEveryMatchingEntryInReverseOrderWithoutSkipping() {
        let entries = (0..<43).map { index in
            ContextEntry(message: ChatMessage(role: "tool", content: index.isMultiple(of: 3) ? "miss" : "HiT"))
        }
        let history = ContextHistoryTools(entries: entries[...])
        var found: [Int] = []
        var before = entries.count
        while before > 0 {
            let result = history.call("search_context_history", arguments: .object([
                "query": .string("hit"), "before": .int(before)
            ]))
            if result == "No matching entries." { break }
            let ids = result.components(separatedBy: "\n\n").compactMap { excerpt in
                Int(excerpt.dropFirst().prefix(while: { $0.isNumber }))
            }
            XCTAssertLessThanOrEqual(ids.count, 8)
            guard let last = ids.last, last < before else { return XCTFail("Search cursor did not advance") }
            found += ids
            before = last
        }
        XCTAssertEqual(found, entries.indices.reversed().filter { !$0.isMultiple(of: 3) })
    }

    func testUnicodeReadPagesReconstructTheOriginalText() {
        let content = String(repeating: "👩🏽‍🚀e\u{301}🇳🇱", count: 3100)
        let history = ContextHistoryTools(entries: [ContextEntry(message: ChatMessage(role: "user", content: content))])
        var reconstructed = ""
        for offset in [0, 4000, 8000] {
            let page = history.call("read_context_history", arguments: .object([
                "entry": .int(0), "offset": .int(offset)
            ]))
            if offset < 8000 {
                let marker = "\n[Continue with offset \(offset + 4000)]"
                XCTAssertTrue(page.hasSuffix(marker))
                reconstructed += page.dropLast(marker.count)
            } else {
                reconstructed += page
            }
        }
        XCTAssertEqual(Array(reconstructed.utf8), Array(("user\n" + content).utf8))
    }

    func testSearchFindsAttachmentMetadataAndToolArgumentsAfterSummary() throws {
        var context = AgentContext()
        context.append(ChatMessage(role: "user", parts: [
            .text("Inspect the attached plan"),
            .file(.reference("asset-47", mimeType: "application/pdf", name: "floor-plan.pdf"))
        ]))
        let lookup = FunctionCall(name: "inspect_asset", arguments: #"{"area":"mezzanine"}"#)
        context.append(ChatMessage(role: "assistant", tool_calls: [ToolCall(id: "call-19", function: lookup)]))
        context.append(ChatMessage(role: "tool", content: "Access via stair B", tool_call_id: "call-19"))
        context.applyCompaction([ChatMessage(role: "user", content: LLMSummaryCompactor.checkpointHeader + "Reviewed")])

        let restored = try JSONDecoder().decode(AgentContext.self, from: JSONEncoder().encode(context))
        let tools = ContextHistoryTools(entries: restored.entries[...])
        for (index, query) in [
            (0, "floor-plan.pdf"), (0, "ASSET-47"), (0, "application/pdf"),
            (1, "inspect_asset"), (1, "mezzanine"), (2, "stair B")
        ] {
            let hits = tools.call("search_context_history", arguments: .object(["query": .string(query)]))
            XCTAssertTrue(hits.hasPrefix("[\(index)]"), "Search for \(query) returned \(hits)")
            XCTAssertFalse(restored.entries[index].isActive)
        }
    }

    func testMalformedCursorsAndQueriesReturnErrors() {
        let history = ContextHistoryTools(entries: [ContextEntry(message: ChatMessage(role: "user", content: "secret"))])
        for arguments: JSONValue in [
            .null, .object([:]), .object(["query": .string(" \n")]),
            .object(["query": .string("secret"), "before": .int(-1)]),
            .object(["query": .string("secret"), "before": .int(Int.max)])
        ] {
            XCTAssertTrue(history.call("search_context_history", arguments: arguments).hasPrefix("ERROR:"))
        }
        for arguments: JSONValue in [
            .object(["entry": .int(-1)]), .object(["entry": .int(1)]), .object(["entry": .string("0")]),
            .object(["entry": .int(0), "offset": .int(-1)]), .object(["entry": .int(0), "offset": .int(Int.max)])
        ] {
            XCTAssertTrue(history.call("read_context_history", arguments: arguments).hasPrefix("ERROR:"))
        }
    }

    func testSearchUsesOnlySuppliedEntriesAndPagesLongResults() {
        let query = JSONValue.object(["query": .string("needle")])
        let empty = ContextHistoryTools(entries: [])
        let local = ContextHistoryTools(entries: [
            ContextEntry(message: ChatMessage(role: "user", content: String(repeating: "a", count: 4200) + "Needle"))
        ])
        XCTAssertEqual(empty.call("search_context_history", arguments: query), "No matching entries.")
        XCTAssertTrue(local.call("search_context_history", arguments: query).contains("Needle"))
        let page = local.call("read_context_history", arguments: .object(["entry": .int(0), "offset": .int(4000)]))
        XCTAssertTrue(page.hasSuffix("Needle"))
    }
}

private actor HistoryClient: AgentLLMClient {
    private(set) var requests: [ChatCompletionRequest] = []

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        requests.append(request)
        let function: FunctionCall
        switch requests.count {
        case 1: function = FunctionCall(name: "search_context_history", arguments: #"{"query":"DOCK SEVEN"}"#)
        case 2:
            let match = try XCTUnwrap(request.messages.last?.content)
            let index = try XCTUnwrap(Int(match.dropFirst().prefix(while: { $0.isNumber })))
            function = FunctionCall(name: "read_context_history", arguments: #"{"entry":\#(index)}"#)
        default:
            return ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "Seven."))])
        }
        let call = ToolCall(id: String(requests.count), function: function)
        return ChatCompletionResponse(
            choices: [Choice(message: ChatMessage(role: "assistant", tool_calls: [call]))],
            usage: Usage(total_tokens: 10, cost: 0.001)
        )
    }
}
