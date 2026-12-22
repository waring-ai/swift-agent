import XCTest
@testable import SwiftAgent

/// Answers turn requests from `replies` and compaction requests from `summaries`, in order.
private actor RecoveryLLMClient: AgentLLMClient {
    private var replies: [Result<Choice, LLMError>]
    private var summaries: [Result<Choice, LLMError>]
    private(set) var requests: [ChatCompletionRequest] = []
    private(set) var summaryRequests: [ChatCompletionRequest] = []

    init(_ replies: [Result<Choice, LLMError>], summaries: [Result<Choice, LLMError>] = []) {
        self.replies = replies
        self.summaries = summaries
    }

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        let usage = Usage(prompt_tokens: 10, completion_tokens: 1, total_tokens: 11, cost: 0.01)
        if request.metadata?.purpose == .compaction {
            summaryRequests.append(request)
            guard !summaries.isEmpty else { throw LLMError.badResponse("no summary scripted") }
            return ChatCompletionResponse(choices: [try summaries.removeFirst().get()], usage: usage)
        }
        requests.append(request)
        guard !replies.isEmpty else { throw LLMError.badResponse("no reply scripted") }
        return ChatCompletionResponse(choices: [try replies.removeFirst().get()], usage: usage)
    }
}

/// `write` succeeds at once; `hang` waits until it is cancelled.
private actor RecoveryProvider: AgentToolProvider {
    private(set) var writes = 0
    private(set) var isHanging = false

    func systemPrompt() async -> String { "" }

    func availableTools() async -> [AgentToolDefinition] {
        ["write", "hang"].map {
            AgentToolDefinition(name: $0, description: "", parameters: .object(["type": .string("object")]))
        }
    }

    func execute(name: String, arguments: JSONValue) async throws -> String {
        if name == "hang" {
            isHanging = true
            try await Task.sleep(for: .seconds(30))
        }
        writes += 1
        return "written"
    }
}

private actor RecoveryLog {
    private(set) var contexts: [AgentContext] = []
    private(set) var compactionFailures: [String] = []

    func updated(_ context: AgentContext) { contexts.append(context) }
    func compactionFailed(_ reason: String) { compactionFailures.append(reason) }

    nonisolated var observer: AgentLoopObserver {
        AgentLoopObserver(
            onContextUpdate: { await self.updated($0) },
            onCompactionFailure: { await self.compactionFailed($0) }
        )
    }
}

final class TurnRecoveryTests: XCTestCase {
    private let log = RecoveryLog()
    private let provider = RecoveryProvider()

    // MARK: - Keeping a failed turn's work

    func testAFailedTurnReportsItsWorkAndCanBeCarriedOn() async throws {
        let llm = RecoveryLLMClient([tools("write"), .failure(.api(503, "Overloaded")), text("Done.")])

        do {
            _ = try await run(llm)
            XCTFail("expected the 503")
        } catch LLMError.api(let code, _) {
            XCTAssertEqual(code, 503)
        }
        let contexts = await log.contexts
        let saved = try XCTUnwrap(contexts.last)
        XCTAssertEqual(saved.history.map(\.role), ["user", "assistant", "tool"])

        let result = try await run(llm, context: saved, userContent: [])

        XCTAssertEqual(result.reply, "Done.")
        XCTAssertEqual(result.messages.map(\.role), ["user", "assistant", "tool", "assistant"])
        let writes = await provider.writes
        XCTAssertEqual(writes, 1, "the write isn't run again")
    }

    func testCancellingDuringAToolKeepsTheCallsBeforeIt() async throws {
        let llm = RecoveryLLMClient([tools("write", "hang", "write")])
        let turn = Task { try await run(llm) }
        while await !provider.isHanging { try await Task.sleep(for: .milliseconds(5)) }
        turn.cancel()

        do {
            _ = try await turn.value
            XCTFail("expected cancellation")
        } catch {}

        let contexts = await log.contexts
        XCTAssertEqual(contexts.count, 1)
        XCTAssertEqual(contexts.last?.history.filter { $0.role == "tool" }.map(\.content), [
            "written", AgentContext.interruptedToolResult, AgentContext.interruptedToolResult
        ])
    }

    func testEmptyContentStillStartsATurnWhenNothingAwaitsAReply() {
        var context = AgentContext(history: [
            ChatMessage(role: "user", content: "Hi"), ChatMessage(role: "assistant", content: "Hello.")
        ])
        context.beginTurn(with: [], turnID: "t")
        XCTAssertEqual(context.history.map(\.role), ["user", "assistant", "user"])
    }

    // MARK: - Cut-off and empty replies

    func testACutOffReplyIsContinuedAndReturnedWhole() async throws {
        let llm = RecoveryLLMClient([text("One, tw", "length"), text("o, thr", "max_tokens"), text("ee.")])

        let result = try await run(llm)

        XCTAssertEqual(result.reply, "One, two, three.")
        XCTAssertEqual(result.context.entries.map(\.kind), [.user, .assistant, .update, .assistant, .update, .assistant])
    }

    func testContinuingStopsAtItsLimitsWithWhatItHas() async throws {
        let endless = RecoveryLLMClient(Array(repeating: text("a", "length"), count: 10))
        let limited = try await run(endless)
        XCTAssertEqual(limited.reply, "aaaa")

        let oneRound = try await run(RecoveryLLMClient([text("a", "length")]), maxIterations: 1)
        XCTAssertEqual(oneRound.reply, "a", "a turn on its last round returns the reply rather than throwing")
    }

    func testSearchableHistoryKeepsTheQuestionWhileContinuing() async throws {
        let llm = RecoveryLLMClient([text("Par", "length"), text("is.")])

        _ = try await run(llm, compaction: AgentCompactionStrategy.searchableHistory(tailTurns: 1))

        let requests = await llm.requests
        XCTAssertEqual(requests.last?.messages.map(\.content), ["Go", "Par", AgentContext.continuationNotice])
    }

    func testAnEmptyReplyIsAskedForAgain() async throws {
        let result = try await run(RecoveryLLMClient([text(" "), text("Here.")]))

        XCTAssertEqual(result.reply, "Here.")
        XCTAssertEqual(result.messages.map(\.role), ["user", "assistant"])
    }

    func testRepeatedlyEmptyRepliesThrowUnlessToolsRan() async throws {
        do {
            _ = try await run(RecoveryLLMClient([text(""), text(""), text(""), text("Too late.")]))
            XCTFail("expected emptyResponse")
        } catch AgentLoopError.emptyResponse {}

        let result = try await run(RecoveryLLMClient([tools("write"), text(""), text(""), text("")]))
        XCTAssertEqual(result.reply, "")
        XCTAssertEqual(result.toolCalls.count, 1)
    }

    func testAFilteredReplyIsNotAskedForAgain() async throws {
        let llm = RecoveryLLMClient([text("", "content_filter"), text("Unreached.")])

        _ = try await run(llm)

        let requests = await llm.requests
        XCTAssertEqual(requests.count, 1)
    }

    // MARK: - Compaction

    func testAFailedSummaryLeavesTheTurnRunningAndIsNotRetriedAtOnce() async throws {
        let llm = RecoveryLLMClient(
            Array(repeating: tools("write"), count: 4) + [text("Done.")],
            summaries: [.failure(.api(500, "Down"))]
        )

        let result = try await run(llm, compaction: summarizing)

        XCTAssertEqual(result.reply, "Done.")
        XCTAssertTrue(result.context.entries.allSatisfy(\.isActive))
        let summaryRequests = await llm.summaryRequests
        XCTAssertEqual(summaryRequests.count, 1)
        let failures = await log.compactionFailures
        XCTAssertEqual(failures, ["Compaction failed: LLM error 500: Down"])
    }

    func testCompactionIsTriedAgainAfterThePause() async throws {
        let llm = RecoveryLLMClient(
            Array(repeating: tools("write"), count: 8) + [text("Done.")],
            summaries: [.failure(.api(500, "Down")), text("Wrote."), text("Wrote."), text("Wrote.")]
        )

        let result = try await run(llm, compaction: summarizing)

        XCTAssertTrue(result.context.entries.contains { $0.kind == .summary })
    }

    func testACutOffSummaryIsNotUsed() async throws {
        let llm = RecoveryLLMClient(
            [tools("write"), tools("write"), text("Done.")],
            summaries: [text("Half a summ", "length")]
        )

        let result = try await run(llm, compaction: summarizing)

        XCTAssertFalse(result.context.entries.contains { $0.kind == .summary })
        let failures = await log.compactionFailures
        XCTAssertEqual(failures, ["Compaction returned no usable summary."])
    }

    func testAnInConversationSummaryThatCallsToolsIsAskedForOnceMore() async throws {
        let llm = RecoveryLLMClient(
            [tools("write"), tools("write"), text("Done.")],
            summaries: [tools("write", "hang"), text("Wrote.")]
        )

        let result = try await run(llm, compaction: summarizingInConversation)

        XCTAssertTrue(result.context.entries.contains { $0.kind == .summary })
        let requests = await llm.summaryRequests
        XCTAssertEqual(requests.count, 2)
        let first = try XCTUnwrap(requests.first)
        let retry = try XCTUnwrap(requests.last)
        // Only additions at the end, so the provider still has the first request in its prompt cache.
        XCTAssertEqual(Array(retry.messages.prefix(first.messages.count)), first.messages)
        XCTAssertEqual(retry.messages.dropFirst(first.messages.count).map(\.role), ["assistant", "tool", "tool"])
        XCTAssertEqual(retry.messages.suffix(2).map(\.tool_call_id), ["c0", "c1"])
        XCTAssertEqual(retry.tools, first.tools)
        XCTAssertEqual(retry.tool_choice, first.tool_choice)
        XCTAssertEqual(retry.metadata?.conversation?.messages(in: retry.metadata?.window), retry.messages)
        let writes = await provider.writes
        XCTAssertEqual(writes, 2, "the summarizer's calls aren't run")
        XCTAssertEqual(result.spend.usd, 0.05, accuracy: 0.0001, "three rounds and both summary requests")
        let failures = await log.compactionFailures
        XCTAssertEqual(failures, [])
    }

    func testASummaryThatKeepsCallingToolsIsGivenUpAfterOneRetry() async throws {
        let llm = RecoveryLLMClient(
            [tools("write"), tools("write"), text("Done.")],
            summaries: [tools("write"), tools("write"), text("Unreached.")]
        )

        let result = try await run(llm, compaction: summarizingInConversation)

        XCTAssertEqual(result.reply, "Done.")
        XCTAssertFalse(result.context.entries.contains { $0.kind == .summary })
        let requests = await llm.summaryRequests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(result.spend.usd, 0.05, accuracy: 0.0001)
        let failures = await log.compactionFailures
        XCTAssertEqual(failures, ["Compaction returned no usable summary."])
    }

    func testCompactingBetweenTurnsStillThrows() async {
        let context = AgentContext(history: [
            ChatMessage(role: "user", content: "Hi"), ChatMessage(role: "assistant", content: "Hello.")
        ])
        do {
            _ = try await AgentLoop.compact(
                context: context, model: "m", connection: connection,
                llm: RecoveryLLMClient([], summaries: [.failure(.api(500, "Down"))])
            )
            XCTFail("expected the 500")
        } catch {}
    }

    // MARK: - Helpers

    private let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")
    /// Summarizes once two rounds of tool calls have run, keeping the last.
    private let summarizing = AgentCompactionStrategy.llmSummary(accumulateTurns: 1, tailTurns: 1)
    private let summarizingInConversation = AgentCompactionStrategy.llmSummary(
        accumulateTurns: 1,
        tailTurns: 1,
        inConversationSummary: true
    )

    private func run(
        _ llm: RecoveryLLMClient,
        context: AgentContext = AgentContext(),
        userContent: [ChatContentPart] = [.text("Go")],
        maxIterations: Int? = nil,
        compaction: AgentCompactionStrategy = .none
    ) async throws -> AgentTurnResult {
        try await AgentLoop.runConversationalTurn(
            context: context,
            userContent: userContent,
            model: "m",
            maxIterations: maxIterations,
            compaction: compaction,
            connection: connection,
            llm: llm,
            provider: provider,
            observer: log.observer
        )
    }

    private func text(_ text: String, _ finishReason: String = "stop") -> Result<Choice, LLMError> {
        .success(Choice(message: ChatMessage(role: "assistant", content: text), finish_reason: finishReason))
    }

    private func tools(_ names: String...) -> Result<Choice, LLMError> {
        let calls = names.enumerated().map { index, name in
            ToolCall(id: "c\(index)", function: FunctionCall(name: name, arguments: "{}"))
        }
        return .success(Choice(message: ChatMessage(role: "assistant", tool_calls: calls), finish_reason: "tool_calls"))
    }
}
