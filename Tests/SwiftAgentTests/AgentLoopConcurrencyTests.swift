import XCTest
@testable import SwiftAgent

/// Answers the first round with `calls`, then a reply.
private actor OneRoundLLMClient: AgentLLMClient {
    let calls: [ToolCall]
    private var rounds = 0

    init(_ calls: [ToolCall]) {
        self.calls = calls
    }

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        rounds += 1
        if rounds == 1 {
            return ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", tool_calls: calls))])
        }
        return ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "done"))])
    }
}

/// `read_a` and `read_b` are read-only and `write` isn't. Each call waits its `ms` argument and records when it
/// started and ended, and how many calls were running at once.
private actor ProbeProvider: AgentToolProvider {
    private(set) var events: [String] = []
    private(set) var maxInFlight = 0
    private var inFlight = 0

    func systemPrompt() async -> String { "" }

    func availableTools() async -> [AgentToolDefinition] {
        [("read_a", true), ("read_b", true), ("write", false)].map { name, isReadOnly in
            AgentToolDefinition(
                name: name,
                description: "",
                parameters: .object(["type": .string("object")]),
                isReadOnly: isReadOnly
            )
        }
    }

    func execute(name: String, arguments: JSONValue) async throws -> String {
        let label = arguments["label"]?.stringValue ?? name
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        events.append("start \(label)")
        if case .int(let milliseconds) = arguments["ms"] {
            try await Task.sleep(for: .milliseconds(milliseconds))
        }
        inFlight -= 1
        events.append("end \(label)")
        return "\(label) done"
    }
}

private actor ObserverLog {
    private(set) var starts: [ToolCallStart] = []
    private(set) var legacyStarts: [String] = []
    private(set) var completions: [ToolCallTrace] = []

    func started(_ start: ToolCallStart) { starts.append(start) }
    func startedLegacy(_ name: String) { legacyStarts.append(name) }
    func completed(_ trace: ToolCallTrace) { completions.append(trace) }
}

final class AgentLoopConcurrencyTests: XCTestCase {
    private let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")

    private func call(_ id: String, _ name: String, label: String, ms: Int) -> ToolCall {
        ToolCall(id: id, function: FunctionCall(name: name, arguments: #"{"label":"\#(label)","ms":\#(ms)}"#))
    }

    private func run(
        _ calls: [ToolCall],
        maxConcurrent: Int,
        provider: ProbeProvider,
        observer: AgentLoopObserver = AgentLoopObserver()
    ) async throws -> AgentTurnResult {
        try await AgentLoop.runConversationalTurn(
            history: [],
            userPrompt: "Go",
            model: "test-model",
            maxConcurrentToolCalls: maxConcurrent,
            connection: connection,
            llm: OneRoundLLMClient(calls),
            provider: provider,
            observer: observer
        )
    }

    func testReadOnlyCallsRunTogetherAndKeepTheirOrderInTheConversation() async throws {
        let provider = ProbeProvider()
        let calls = [
            call("c1", "read_a", label: "slow", ms: 150),
            call("c2", "read_b", label: "fast", ms: 10),
        ]

        let result = try await run(calls, maxConcurrent: 4, provider: provider)

        let maxInFlight = await provider.maxInFlight
        let events = await provider.events
        XCTAssertEqual(maxInFlight, 2)
        // Concurrent calls may reach the provider in either order; they finish by duration.
        XCTAssertEqual(Set(events.prefix(2)), ["start slow", "start fast"])
        XCTAssertEqual(Array(events.suffix(2)), ["end fast", "end slow"])
        let toolMessages = result.messages.filter { $0.role == "tool" }
        XCTAssertEqual(toolMessages.map(\.tool_call_id), ["c1", "c2"])
        XCTAssertEqual(toolMessages.map(\.content), ["slow done", "fast done"])
        XCTAssertEqual(result.toolCalls.map(\.name), ["read_a", "read_b"])
    }

    func testCallsRunOneAtATimeByDefault() async throws {
        let provider = ProbeProvider()
        let calls = [
            call("c1", "read_a", label: "first", ms: 30),
            call("c2", "read_b", label: "second", ms: 1),
        ]

        _ = try await run(calls, maxConcurrent: 1, provider: provider)

        let maxInFlight = await provider.maxInFlight
        let events = await provider.events
        XCTAssertEqual(maxInFlight, 1)
        XCTAssertEqual(events, ["start first", "end first", "start second", "end second"])
    }

    func testConcurrencyStaysWithinTheLimit() async throws {
        let provider = ProbeProvider()
        let calls = (1...5).map { call("c\($0)", "read_a", label: "r\($0)", ms: 30) }

        let result = try await run(calls, maxConcurrent: 2, provider: provider)

        let maxInFlight = await provider.maxInFlight
        XCTAssertEqual(maxInFlight, 2)
        XCTAssertEqual(result.messages.filter { $0.role == "tool" }.map(\.content), (1...5).map { "r\($0) done" })
    }

    func testAWriteWaitsForTheCallsBeforeItAndRunsAlone() async throws {
        let provider = ProbeProvider()
        let calls = [
            call("c1", "read_a", label: "r1", ms: 60),
            call("c2", "read_b", label: "r2", ms: 10),
            call("c3", "write", label: "w", ms: 10),
            call("c4", "read_a", label: "r3", ms: 10),
            call("c5", "read_b", label: "r4", ms: 40),
        ]

        let result = try await run(calls, maxConcurrent: 8, provider: provider)

        let events = await provider.events
        XCTAssertEqual(events.count, 10)
        XCTAssertEqual(Set(events[0..<2]), ["start r1", "start r2"])
        XCTAssertEqual(Array(events[2..<4]), ["end r2", "end r1"])
        XCTAssertEqual(Array(events[4..<6]), ["start w", "end w"])
        XCTAssertEqual(Set(events[6..<8]), ["start r3", "start r4"])
        XCTAssertEqual(Array(events[8..<10]), ["end r3", "end r4"])
        XCTAssertEqual(result.messages.filter { $0.role == "tool" }.map(\.tool_call_id), ["c1", "c2", "c3", "c4", "c5"])
    }

    func testObserverStartsMatchTracesByID() async throws {
        let provider = ProbeProvider()
        let log = ObserverLog()
        let observer = AgentLoopObserver(
            onToolCallStart: { name, _ in await log.startedLegacy(name) },
            onToolCallComplete: { trace in await log.completed(trace) },
            onToolCallStarted: { start in await log.started(start) }
        )
        let calls = [
            call("same", "read_a", label: "slow", ms: 120),
            call("same", "read_b", label: "fast", ms: 5),
        ]

        let result = try await run(calls, maxConcurrent: 4, provider: provider, observer: observer)

        let starts = await log.starts
        let legacyStarts = await log.legacyStarts
        let completions = await log.completions
        XCTAssertEqual(legacyStarts, ["read_a", "read_b"])
        XCTAssertEqual(starts.map(\.name), ["read_a", "read_b"])
        XCTAssertEqual(starts.map(\.callID), ["same", "same"])
        XCTAssertEqual(starts.first?.arguments["label"], .string("slow"))
        // The fast call finishes first; ids, not order or the model's repeated call id, pair each with its start.
        XCTAssertEqual(completions.map(\.resultSummary), ["fast done", "slow done"])
        XCTAssertEqual(completions.map(\.result), ["fast done", "slow done"])
        XCTAssertEqual(completions.map(\.id), [starts[1].id, starts[0].id])
        XCTAssertEqual(result.toolCalls.map(\.id), starts.map(\.id))
    }

    func testTraceKeepsMultilineOutputAndDecodesWithoutIt() async throws {
        let label = String(repeating: "line  one\n\n  line two  ", count: 12)
        let log = ObserverLog()
        let call = ToolCall(
            id: "c1",
            function: FunctionCall(name: "read_a", arguments: JSONValue.object(["label": .string(label)]).displayText)
        )
        let result = try await run(
            [call],
            maxConcurrent: 1,
            provider: ProbeProvider(),
            observer: AgentLoopObserver(onToolCallComplete: { await log.completed($0) })
        )

        let trace = try XCTUnwrap(result.toolCalls.first)
        let completions = await log.completions
        XCTAssertEqual(completions, [trace])
        XCTAssertEqual(trace.result, label + " done")
        XCTAssertEqual(trace.resultSummary, AgentLoop.summarize(label + " done", limit: 100))
        let encoded = try JSONEncoder().encode(trace)
        XCTAssertEqual(try JSONDecoder().decode(ToolCallTrace.self, from: encoded), trace)

        var old = trace
        old.result = nil
        let legacy = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains(#""result""#))
        XCTAssertEqual(try JSONDecoder().decode(ToolCallTrace.self, from: legacy), old)
    }

    func testBatchesGroupConsecutiveReadOnlyCalls() {
        let calls = ["r", "r", "w", "r", "w", "w", "r", "r", "r"].enumerated().map { index, name in
            ToolCall(id: "\(index)", function: FunctionCall(name: name, arguments: "{}"))
        }

        XCTAssertEqual(
            AgentLoop.batches(of: calls, readOnlyNames: ["r"], maxConcurrent: 3),
            [0..<2, 2..<3, 3..<4, 4..<5, 5..<6, 6..<9]
        )
        XCTAssertEqual(
            AgentLoop.batches(of: calls, readOnlyNames: ["r"], maxConcurrent: 1),
            (0..<9).map { $0..<($0 + 1) }
        )
    }

    func testToolDefinitionsDecodeWithoutTheReadOnlyFlag() throws {
        let json = Data(#"{"name":"echo","description":"Echo.","parameters":{"type":"object"}}"#.utf8)
        let decoded = try JSONDecoder().decode(AgentToolDefinition.self, from: json)
        XCTAssertFalse(decoded.isReadOnly)

        let readOnly = AgentToolDefinition(name: "echo", description: "", parameters: .object([:]), isReadOnly: true)
        let roundTripped = try JSONDecoder().decode(AgentToolDefinition.self, from: JSONEncoder().encode(readOnly))
        XCTAssertEqual(roundTripped, readOnly)
    }
}
