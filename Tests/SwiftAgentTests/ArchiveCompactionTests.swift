import XCTest
@testable import SwiftAgent

final class ArchiveCompactionTests: XCTestCase {
    private let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")

    // MARK: - Projection

    func testSendsEverythingBelowTheThreshold() {
        let messages = Self.session(rounds: 4, resultLength: 200)
        let strategy = AgentCompactionStrategy.archive()

        XCTAssertEqual(strategy.compact(messages), messages)
    }

    func testArchivesOlderNotedResultsInOneBatchAndKeepsTheTail() {
        let messages = Self.session(rounds: 6, resultLength: 2_000)
        let compactor = ArchiveCompactor(config: ArchiveConfig(tokenThreshold: 2_000, tailTurns: 2))

        let projected = compactor.compact(messages)

        let pointers = projected.indices.filter { ArchiveCompactor.isPointer(projected[$0]) }
        XCTAssertFalse(pointers.isEmpty)
        for index in pointers {
            XCTAssertEqual(projected[index].tool_call_id, messages[index].tool_call_id)
            XCTAssertTrue(projected[index].content?.contains("call \(messages[index].tool_call_id ?? "")") == true)
        }
        let lastTwoResults = messages.indices.filter { messages[$0].role == "tool" }.suffix(2)
        for index in lastTwoResults {
            XCTAssertEqual(projected[index], messages[index])
        }
        XCTAssertEqual(projected.count, messages.count)
        XCTAssertEqual(projected.filter { $0.role != "tool" }, messages.filter { $0.role != "tool" })
    }

    func testDecisionsNeverChangeAsTheConversationGrows() {
        let messages = Self.session(rounds: 30, resultLength: 1_500)
        let compactor = ArchiveCompactor(config: ArchiveConfig(tokenThreshold: 3_000, tailTurns: 2))
        let full = compactor.archivedIndices(in: messages)
        var batches = 0
        var previous: Set<Int> = []
        for end in messages.indices where end == messages.count - 1 || messages[end + 1].role == "assistant" {
            let archived = compactor.archivedIndices(in: Array(messages[...end]))
            XCTAssertTrue(previous.isSubset(of: archived), "a pointer went back to its result at \(end)")
            XCTAssertTrue(archived.isSubset(of: full))
            if archived != previous {
                batches += 1
            }
            previous = archived
        }
        XCTAssertGreaterThan(batches, 1)
        XCTAssertLessThan(batches, 10, "archiving should happen in a few large batches, not every round")
    }

    func testResultsWaitForANoteUntilTheConversationIsHalfAgainTheThreshold() {
        let threshold = 2_000
        let compactor = ArchiveCompactor(config: ArchiveConfig(tokenThreshold: threshold, tailTurns: 1))
        let silent = Self.session(rounds: 4, resultLength: 2_200, notes: false)
        XCTAssertGreaterThanOrEqual(ArchiveCompactor.estimatedTokens(in: silent), threshold)
        XCTAssertLessThan(ArchiveCompactor.estimatedTokens(in: silent) * 2, threshold * 3)
        XCTAssertTrue(compactor.archivedIndices(in: silent).isEmpty)

        let larger = Self.session(rounds: 6, resultLength: 2_200, notes: false)
        XCTAssertFalse(compactor.archivedIndices(in: larger).isEmpty)
    }

    func testResultsWithAttachmentsStay() {
        var messages = Self.session(rounds: 6, resultLength: 2_000)
        let first = messages.firstIndex { $0.role == "tool" }!
        messages[first].parts = [
            .text(String(repeating: "x", count: 2_000)),
            .image(ChatAttachment(source: .reference("img"), mimeType: "image/png", name: "shot.png"))
        ]
        let compactor = ArchiveCompactor(config: ArchiveConfig(tokenThreshold: 2_000, tailTurns: 2))

        XCTAssertEqual(compactor.compact(messages)[first], messages[first])
    }

    func testConfigurationRoundTripsAndOlderEncodingsDecode() throws {
        let strategy = AgentCompactionStrategy.archive(tokenThreshold: 90_000, tailTurns: 5)
        let decoded = try JSONDecoder().decode(AgentCompactionStrategy.self, from: JSONEncoder().encode(strategy))
        XCTAssertEqual(decoded, strategy)

        let sparse = try JSONDecoder().decode(ArchiveConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(sparse, ArchiveConfig())
        XCTAssertEqual(sparse.tokenThreshold, 250_000)
    }

    // MARK: - History tools

    func testReadsAnArchivedResultByCallIDAndSearchesSeveralTerms() {
        let tools = ContextHistoryTools(entries: ArraySlice(AgentContext(history: [
            ChatMessage(role: "user", content: "Find the depot"),
            ChatMessage(role: "assistant", tool_calls: [ToolCall(id: "c7", function: FunctionCall(name: "lookup", arguments: "{}"))]),
            ChatMessage(role: "tool", content: "Route 404 is served by depot 149", tool_call_id: "c7", name: "lookup"),
            ChatMessage(role: "assistant", content: "Contract 878 applies")
        ]).entries))

        XCTAssertEqual(tools.call("read_context_history", arguments: .object(["id": .string("c7")])),
                       "tool\nlookup\nc7\nRoute 404 is served by depot 149")
        XCTAssertTrue(tools.call("read_context_history", arguments: .object(["id": .string("nope")])).hasPrefix("ERROR"))

        let found = tools.call("search_context_history", arguments: .object([
            "terms": .array([.string("DEPOT 149"), .string("contract 878")])
        ]))
        XCTAssertTrue(found.contains("[2] tool"))
        XCTAssertTrue(found.contains("[3] assistant"))
        XCTAssertTrue(tools.call("search_context_history", arguments: .object([:])).hasPrefix("ERROR"))
    }

    // MARK: - Agent loop

    func testDefaultStrategyOffersHistoryToolsWithoutArchiveGuidanceBeforeCompaction() async {
        let request = await AgentLoop.prepareRequest(
            context: AgentContext(history: Self.session(rounds: 3, resultLength: 500)),
            userContent: [.text("Next")],
            model: "test",
            connection: connection,
            provider: StaticAgentToolProvider(systemPrompt: "System.", tools: [])
        )

        XCTAssertEqual(request.tools, ContextHistoryTools.definitions.map(\.chatTool))
        XCTAssertFalse(request.messages.first?.content?.contains(ArchiveCompactor.guidance) == true)
        XCTAssertFalse(request.messages.contains(where: ArchiveCompactor.isPointer))
    }

    func testHistoryToolsStayInOrderAcrossTheFirstSummary() async throws {
        let llm = ArchiveReplyClient()
        let provider = StaticAgentToolProvider(systemPrompt: "System.", tools: [])
        let delegation = AgentDelegation()
        let turn = try await AgentLoop.runConversationalTurn(
            context: AgentContext(),
            userPrompt: "Start",
            model: "test",
            connection: connection,
            llm: llm,
            provider: provider,
            delegation: delegation
        )
        let compacted = try await AgentLoop.compact(
            context: turn.context,
            model: "test",
            connection: connection,
            llm: llm,
            provider: provider,
            delegation: delegation
        )
        let next = await AgentLoop.prepareRequest(
            context: compacted.context,
            userContent: [.text("Next")],
            model: "test",
            connection: connection,
            provider: provider,
            delegation: delegation
        )

        let requests = await llm.requests
        let first = try XCTUnwrap(requests.first)
        let summary = try XCTUnwrap(requests.first { $0.metadata?.purpose == .compaction })
        XCTAssertEqual(
            first.tools?.map(\.function.name),
            ["search_context_history", "read_context_history", "delegate"]
        )
        XCTAssertEqual(summary.tools, first.tools)
        XCTAssertEqual(next.tools, first.tools)
        XCTAssertTrue(next.messages.first?.content?.hasSuffix(ArchiveCompactor.guidance) == true)
    }

    func testTurnKeepsHistoryToolsAndAddsGuidanceWhenResultsAreArchived() async throws {
        let llm = ArchiveReplyClient()
        let compactor = ArchiveCompactor(config: ArchiveConfig(tokenThreshold: 2_000, tailTurns: 2))
        let result = try await AgentLoop.runConversationalTurn(
            context: AgentContext(id: "conv", history: Self.session(rounds: 6, resultLength: 2_000)),
            userPrompt: "Which depot?",
            model: "test",
            compaction: compactor,
            connection: connection,
            llm: llm,
            provider: StaticAgentToolProvider(systemPrompt: "System.", tools: [])
        )

        let requests = await llm.requests
        let turn = try XCTUnwrap(requests.first { $0.metadata?.purpose == .turn })
        XCTAssertTrue(turn.messages.contains(where: ArchiveCompactor.isPointer))
        XCTAssertEqual(turn.tools, ContextHistoryTools.definitions.map(\.chatTool))
        XCTAssertTrue(turn.messages.first?.content?.contains(ArchiveCompactor.guidance) == true)
        let metadata = try XCTUnwrap(turn.metadata)
        let window = try XCTUnwrap(metadata.window)
        XCTAssertEqual(metadata.conversation?.messages(in: window), turn.messages)
        // The originals stay in the conversation.
        XCTAssertFalse(result.context.history.contains(where: ArchiveCompactor.isPointer))
    }

    func testSummarizesWithinTheConversationWhenPointersNoLongerSuffice() async throws {
        let llm = ArchiveReplyClient()
        let compactor = ArchiveCompactor(config: ArchiveConfig(tokenThreshold: 2_000, tailTurns: 1))
        // Long notes can't be archived, so only a summary brings the conversation back under the threshold.
        let messages = Self.session(rounds: 8, resultLength: 6_000, noteLength: 1_500)
        XCTAssertFalse(compactor.archivedIndices(in: messages).isEmpty)
        let turnContext = AgentCompactionContext(systemPrompt: "System.", tools: [])

        let result = try await compactor.prepareTurn(
            messages: messages,
            model: "test",
            connection: connection,
            llm: llm,
            turnContext: turnContext
        )

        XCTAssertTrue(result.canonicalMessages.contains(where: LLMSummaryCompactor.isCheckpoint))
        XCTAssertLessThan(ArchiveCompactor.estimatedTokens(in: result.requestMessages), 2_000)
        let requests = await llm.requests
        let summary = try XCTUnwrap(requests.first)
        // The summary request repeats the conversation as the turn sent it, pointers included.
        XCTAssertEqual(summary.messages.first?.content, "System.")
        XCTAssertTrue(summary.messages.contains(where: ArchiveCompactor.isPointer))
        XCTAssertTrue(summary.messages.last?.content?.contains("keep the call ID") == true)
    }

    func testASummaryPartwayThroughATurnKeepsItsQuestion() async throws {
        let compactor = ArchiveCompactor(config: ArchiveConfig(tokenThreshold: 2_000, tailTurns: 1))
        var messages = [
            ChatMessage(role: "user", content: "Track order 531"),
            ChatMessage(role: "assistant", content: "Tracking it."),
            ChatMessage(role: "user", content: "Which depot serves it?")
        ]
        for round in 1...6 {
            messages.append(ChatMessage(role: "assistant", content: String(repeating: "thinking ", count: 200), tool_calls: [
                ToolCall(id: "q\(round)", function: FunctionCall(name: "read_record", arguments: "{}"))
            ]))
            messages.append(ChatMessage(role: "tool", content: String(repeating: "r", count: 3_000),
                                        tool_call_id: "q\(round)", name: "read_record"))
        }

        let result = try await compactor.prepareTurn(
            messages: messages,
            model: "test",
            connection: connection,
            llm: ArchiveReplyClient(),
            turnContext: AgentCompactionContext(systemPrompt: "System.", tools: [])
        )

        let checkpoint = try XCTUnwrap(result.canonicalMessages.firstIndex(where: LLMSummaryCompactor.isCheckpoint))
        XCTAssertEqual(result.canonicalMessages[checkpoint + 1], messages[2])
        XCTAssertEqual(result.canonicalMessages.first, messages[0])
        XCTAssertEqual(LLMSummaryCompactor.openQuestion(in: messages + [
            ChatMessage(role: "assistant", content: "Depot 149.")
        ]), nil)
    }

    // MARK: - Fixtures

    /// A goal, then `rounds` tool calls, each answered with a result of `resultLength` characters and, with
    /// `notes`, followed by a reply.
    private static func session(
        rounds: Int,
        resultLength: Int,
        notes: Bool = true,
        noteLength: Int = 20
    ) -> [ChatMessage] {
        var messages = [ChatMessage(role: "user", content: "Track order 531")]
        for round in 1...rounds {
            let id = "c\(round)"
            messages.append(ChatMessage(role: "assistant", tool_calls: [
                ToolCall(id: id, function: FunctionCall(name: "read_record", arguments: "{}"))
            ]))
            messages.append(ChatMessage(
                role: "tool",
                content: "Record \(round): " + String(repeating: "x", count: resultLength),
                tool_call_id: id,
                name: "read_record"
            ))
            if notes {
                messages.append(ChatMessage(role: "assistant", content: "Note \(round) " + String(repeating: "n", count: noteLength)))
                messages.append(ChatMessage(role: "user", content: "Continue"))
            }
        }
        return messages
    }
}

/// Answers turn rounds with a reply and anything else, a compactor's own request, with a summary.
private actor ArchiveReplyClient: AgentLLMClient {
    private(set) var requests: [ChatCompletionRequest] = []

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        requests.append(request)
        let text = request.metadata?.purpose == .turn ? "Depot 149." : "Order 531 is on route 404."
        return ChatCompletionResponse(
            choices: [Choice(message: ChatMessage(role: "assistant", content: text))],
            usage: Usage(total_tokens: 10, cost: 0.001)
        )
    }
}
