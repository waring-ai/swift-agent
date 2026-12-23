import XCTest
@testable import SwiftAgent

final class ContextUsageTests: XCTestCase {
    private let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")

    // MARK: - Figures

    func testPercentReachesAHundredOnlyWhenCompactionIsDue() {
        XCTAssertEqual(ContextUsage(used: 999, limit: 1_000, unit: .tokens).percent, 99)
        XCTAssertFalse(ContextUsage(used: 999, limit: 1_000, unit: .tokens).isFull)
        XCTAssertEqual(ContextUsage(used: 1_000, limit: 1_000, unit: .tokens).percent, 100)

        let over = ContextUsage(used: 1_400, limit: 1_000, unit: .tokens)
        XCTAssertTrue(over.isFull)
        XCTAssertEqual(over.fraction, 1)
        XCTAssertEqual(ContextUsage(used: 5, limit: 0, unit: .tokens).percent, 100)
    }

    // MARK: - Strategies

    func testStrategiesWithNoPointToFillUpTowardsHaveNoUsage() {
        let context = AgentContext(history: Self.rounds(3))
        for strategy in [AgentCompactionStrategy.none, .searchableHistory(), .observationMasking()] {
            XCTAssertNil(strategy.contextUsage(of: context))
        }
        XCTAssertNil(UnmeasuredCompactor().contextUsage(of: context), "custom compactors needn't say")
    }

    func testArchiveCountsWhatTheNextRequestSends() throws {
        let strategy = AgentCompactionStrategy.archive(tokenThreshold: 2_000, tailTurns: 2)
        let small = AgentContext(history: Self.rounds(2, resultLength: 2_000))
        let usage = try XCTUnwrap(strategy.contextUsage(of: small))
        XCTAssertEqual(usage.used, ArchiveCompactor.estimatedTokens(in: small.history))
        XCTAssertEqual(usage.limit, 2_000)
        XCTAssertEqual(usage.unit, .tokens)

        let large = AgentContext(history: Self.rounds(6, resultLength: 2_000))
        XCTAssertNotEqual(strategy.compact(large.history), large.history)
        let archived = try XCTUnwrap(strategy.contextUsage(of: large))
        XCTAssertEqual(archived.used, ArchiveCompactor.estimatedTokens(in: strategy.compact(large.history)))
        XCTAssertLessThan(archived.used, ArchiveCompactor.estimatedTokens(in: large.history))
    }

    func testSummaryCountsRoundsSinceTheLastCheckpoint() {
        let strategy = AgentCompactionStrategy.llmSummary(accumulateTurns: 3, tailTurns: 1)
        var history = Self.rounds(3)
        XCTAssertEqual(strategy.contextUsage(of: AgentContext(history: history)),
                       ContextUsage(used: 3, limit: 4, unit: .toolRounds))

        history.append(ChatMessage(role: "user", content: "\(LLMSummaryCompactor.checkpointHeader)\nSo far."))
        XCTAssertEqual(strategy.contextUsage(of: AgentContext(history: history))?.percent, 0)
        history += Self.rounds(1)
        XCTAssertEqual(strategy.contextUsage(of: AgentContext(history: history))?.percent, 25)
    }

    func testSummaryReportsWhicheverTriggerIsNearer() {
        let strategy = AgentCompactionStrategy.hybrid(accumulateTurns: 8, tailTurns: 2, tokenThreshold: 1_000)
        let context = AgentContext(history: Self.rounds(5, resultLength: 10))

        XCTAssertEqual(strategy.contextUsage(of: context, lastPromptTokens: 900),
                       ContextUsage(used: 900, limit: 1_000, unit: .tokens))
        XCTAssertEqual(strategy.contextUsage(of: context, lastPromptTokens: 100),
                       ContextUsage(used: 5, limit: 10, unit: .toolRounds))
    }

    func testAnUnreportedPromptIsEstimatedFromThePromptAndMessages() {
        let strategy = AgentCompactionStrategy.llmSummary(accumulateTurns: 50, tokenThreshold: 1_000)
        var context = AgentContext(literal: String(repeating: "p", count: 2_000))
        context.append(ChatMessage(role: "user", content: String(repeating: "u", count: 1_000)))

        XCTAssertEqual(strategy.contextUsage(of: context), ContextUsage(used: 750, limit: 1_000, unit: .tokens))
    }

    // MARK: - Loop

    /// The figure must agree with the loop: it climbs to the trigger, and drops in the round that compacts.
    func testATurnReportsUsageThatDropsWhenItCompacts() async throws {
        let usages = Recorder<ContextUsage>()
        let requests = Recorder<ChatCompletionRequest>()
        let llm = ToolCallingLLM(rounds: 5, requests: requests)

        let result = try await AgentLoop.runConversationalTurn(
            context: AgentContext(),
            userPrompt: "Go",
            model: "m",
            compaction: AgentCompactionStrategy.llmSummary(accumulateTurns: 3, tailTurns: 1),
            connection: connection,
            llm: llm,
            provider: EchoProvider(),
            observer: AgentLoopObserver(onContextUsage: { await usages.record($0) })
        )

        let reported = await usages.values
        XCTAssertEqual(reported.first?.used, 0)
        XCTAssertEqual(reported.map(\.used), [0, 1, 1, 2, 2, 3, 3, 4, 1, 2, 2, 2])
        XCTAssertEqual(reported.filter(\.isFull).count, 1)
        let compactions = await requests.values.filter { $0.metadata?.purpose == .compaction }
        XCTAssertEqual(compactions.count, 1)
        let sent = await requests.values.filter { $0.metadata?.purpose == .turn }
        XCTAssertEqual(sent.map { $0.metadata?.contextUsage?.used }, [0, 1, 2, 3, 1, 2])
        XCTAssertEqual(reported.last?.used, LLMSummaryCompactor.toolRoundStarts(in: result.context.history).count)
    }

    func testMetadataWithoutUsageStillDecodes() throws {
        let decoded = try JSONDecoder().decode(AgentRequestMetadata.self, from: Data(#"{"purpose":"turn"}"#.utf8))
        XCTAssertNil(decoded.contextUsage)
    }

    // MARK: - Helpers

    private static func rounds(_ count: Int, resultLength: Int = 40) -> [ChatMessage] {
        (0..<count).flatMap { index -> [ChatMessage] in
            let id = "c\(index)-\(UUID().uuidString)"
            return [
                ChatMessage(role: "user", content: "Question \(index)"),
                ChatMessage(role: "assistant", content: "Looking.", tool_calls: [
                    ToolCall(id: id, function: FunctionCall(name: "echo", arguments: "{}"))
                ]),
                ChatMessage(role: "tool", content: String(repeating: "x", count: resultLength), tool_call_id: id, name: "echo"),
                ChatMessage(role: "assistant", content: "Answer \(index)")
            ]
        }
    }
}

private struct UnmeasuredCompactor: AgentContextCompactor {
    func compact(_ messages: [ChatMessage]) -> [ChatMessage] { messages }
}

private actor Recorder<Value: Sendable> {
    private(set) var values: [Value] = []

    func record(_ value: Value) {
        values.append(value)
    }
}

/// Calls a tool for `rounds` rounds, then answers. Summarizes when asked to compact.
private actor ToolCallingLLM: AgentLLMClient {
    private let rounds: Int
    private let requests: Recorder<ChatCompletionRequest>
    private var done = 0

    init(rounds: Int, requests: Recorder<ChatCompletionRequest>) {
        self.rounds = rounds
        self.requests = requests
    }

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        await requests.record(request)
        let message: ChatMessage
        if request.metadata?.purpose == .compaction {
            message = ChatMessage(role: "assistant", content: "Summary.")
        } else if done < rounds {
            done += 1
            message = ChatMessage(role: "assistant", tool_calls: [
                ToolCall(id: "call-\(done)", function: FunctionCall(name: "echo", arguments: "{}"))
            ])
        } else {
            message = ChatMessage(role: "assistant", content: "Done.")
        }
        return ChatCompletionResponse(choices: [Choice(message: message, finish_reason: nil)])
    }
}

private struct EchoProvider: AgentToolProvider {
    func systemPrompt() async -> String { "Test." }

    func availableTools() async -> [AgentToolDefinition] {
        [AgentToolDefinition(name: "echo", description: "Echoes.", parameters: .object([:]))]
    }

    func execute(name: String, arguments: JSONValue) async throws -> String { "echo" }
}
