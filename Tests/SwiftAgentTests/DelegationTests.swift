import XCTest
@testable import SwiftAgent

/// Answers each agent from its own script, by agent id; the last reply repeats.
private actor AgentScriptClient: AgentLLMClient {
    enum Reply {
        case text(String)
        case call(String, String)
        case fail
        /// Replies once this many requests are waiting here, which only happens if their agents run together.
        case meet(Int, String)
        case hang
    }

    private var scripts: [String: [Reply]]
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var requests: [ChatCompletionRequest] = []

    init(_ scripts: [String: [Reply]]) {
        self.scripts = scripts
    }

    func requests(from agent: String) -> [ChatCompletionRequest] {
        requests.filter { $0.metadata?.agent?.id == agent }
    }

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        requests.append(request)
        let id = request.metadata?.agent?.id ?? ""
        let script = scripts[id] ?? []
        if script.count > 1 { scripts[id] = Array(script.dropFirst()) }
        switch script.first ?? .fail {
        case .text(let text):
            return reply(ChatMessage(role: "assistant", content: text))
        case .call(let name, let arguments):
            let call = ToolCall(id: "c\(requests.count)", function: FunctionCall(name: name, arguments: arguments))
            return reply(ChatMessage(role: "assistant", tool_calls: [call]))
        case .fail:
            throw LLMError.api(503, "Overloaded")
        case .meet(let count, let text):
            if waiting.count + 1 == count {
                waiting.forEach { $0.resume() }
                waiting = []
            } else {
                await withCheckedContinuation { waiting.append($0) }
            }
            return reply(ChatMessage(role: "assistant", content: text))
        case .hang:
            try await Task.sleep(for: .seconds(60))
            throw LLMError.badResponse("unreachable")
        }
    }

    private func reply(_ message: ChatMessage) -> ChatCompletionResponse {
        ChatCompletionResponse(
            choices: [Choice(message: message)],
            usage: Usage(prompt_tokens: 10, completion_tokens: 1, total_tokens: 11, cost: 1)
        )
    }
}

private actor EventLog {
    private(set) var events: [DelegationEvent] = []
    private(set) var contexts: [AgentContext] = []
    private(set) var transcripts: [String: AgentContext] = [:]
    private(set) var spent = 0.0

    func add(_ event: DelegationEvent) { events.append(event) }
    func add(_ context: AgentContext) { contexts.append(context) }
    func add(_ transcript: AgentContext, of run: DelegatedRun) { transcripts[run.id] = transcript }
    func spend(_ delta: Spend) -> Double {
        spent += delta.usd
        return spent
    }
}

private struct ReadWriteProvider: AgentToolProvider {
    func systemPrompt() async -> String { "You edit files." }

    func availableTools() async -> [AgentToolDefinition] {
        [("read", true), ("write", false), ("delegate", true)].map { name, isReadOnly in
            AgentToolDefinition(
                name: name,
                description: "the provider's own",
                parameters: .object(["type": .string("object")]),
                isReadOnly: isReadOnly
            )
        }
    }

    func execute(name: String, arguments: JSONValue) async throws -> String { "\(name) done" }
}

final class DelegationTests: XCTestCase {
    private static let twoTasks = #"""
        {"tasks":[{"title":"Look","instructions":"Read it."},{"title":"Change","instructions":"Edit it.","can_edit":true}]}
        """#

    private func run(
        _ client: AgentScriptClient,
        retryPolicy: LLMRetryPolicy = .none,
        delegation: AgentDelegation? = AgentDelegation(),
        observer: AgentLoopObserver = AgentLoopObserver()
    ) async throws -> AgentTurnResult {
        try await AgentLoop.runConversationalTurn(
            context: AgentContext(),
            userPrompt: "Go",
            model: "test-model",
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: client,
            retryPolicy: retryPolicy,
            provider: ReadWriteProvider(),
            delegation: delegation,
            observer: observer,
            agent: AgentIdentity(id: "lead", name: "Lead")
        )
    }

    private func toolNames(_ request: ChatCompletionRequest?) -> Set<String> {
        Set((request?.tools ?? []).map(\.function.name))
    }

    // MARK: - Working

    func testHelpersWorkTogetherAndReportInTheOrderOfTheirTasks() async throws {
        let client = AgentScriptClient([
            "lead": [.call("delegate", Self.twoTasks), .text("Done.")],
            "lead.helper-1": [.meet(2, "Looked.")],
            "lead.helper-2": [.meet(2, "Changed.")]
        ])

        let result = try await run(client)

        let entry = try XCTUnwrap(result.context.entries.first { $0.kind == .toolResult })
        XCTAssertEqual(entry.message.content, "## 1. Look\nLooked.\n\n## 2. Change\nChanged.")
        XCTAssertEqual(entry.delegation?.map(\.outcome), [.finished, .finished])
        XCTAssertEqual(entry.delegation?.map(\.canEdit), [false, true])
        XCTAssertEqual(entry.delegation?.first?.agent.parentID, "lead")
        XCTAssertEqual(result.spend.usd, 4, "two rounds of its own and one of each helper")
    }

    func testHelpersStartAfreshWithTheToolsTheirTaskAllows() async throws {
        let client = AgentScriptClient([
            "lead": [.call("delegate", Self.twoTasks), .text("Done.")],
            "lead.helper-1": [.text("Looked.")],
            "lead.helper-2": [.text("Changed.")]
        ])

        _ = try await run(client)

        let lead = await client.requests(from: "lead").first
        let reader = await client.requests(from: "lead.helper-1").first
        let editor = await client.requests(from: "lead.helper-2").first
        XCTAssertEqual(toolNames(lead), ContextHistoryTools.names.union(["read", "write", "delegate"]))
        let offered = lead?.tools?.filter { $0.function.name == "delegate" } ?? []
        XCTAssertEqual(offered.count, 1)
        XCTAssertNotEqual(offered.first?.function.description, "the provider's own")
        XCTAssertEqual(toolNames(reader), ContextHistoryTools.names.union(["read"]))
        XCTAssertEqual(toolNames(editor), ContextHistoryTools.names.union(["read", "write"]))
        XCTAssertEqual(reader?.messages.map(\.role), ["system", "user"])
        XCTAssertEqual(reader?.messages.last?.content, "Read it.")
        XCTAssertTrue(reader?.messages.first?.content?.hasPrefix("You edit files.") == true)
    }

    func testAReaderThatCallsAnEditingToolIsRefused() async throws {
        let log = EventLog()
        let client = AgentScriptClient([
            "lead": [.call("delegate", #"{"tasks":[{"title":"Look","instructions":"Read."}]}"#), .text("Done.")],
            "lead.helper-1": [.call("write", "{}"), .text("Couldn't.")]
        ])

        _ = try await run(client, delegation: AgentDelegation(onTranscript: { await log.add($1, of: $0) }))

        let transcript = await log.transcripts["lead.helper-1"]
        let answer = transcript?.entries.first { $0.kind == .toolResult }?.message.content
        XCTAssertTrue(answer?.hasPrefix("ERROR") == true, answer ?? "no result")
        XCTAssertEqual(transcript?.entries.last?.message.content, "Couldn't.")
    }

    func testWithoutDelegationTheProvidersOwnToolOfThatNameRuns() async throws {
        let client = AgentScriptClient(["lead": [.call("delegate", "{}"), .text("Done.")]])

        let result = try await run(client, delegation: nil)

        let entry = result.context.entries.first { $0.kind == .toolResult }
        XCTAssertEqual(entry?.message.content, "delegate done")
        XCTAssertNil(entry?.delegation)
    }

    func testEventsFollowEachHelper() async throws {
        let log = EventLog()
        let client = AgentScriptClient([
            "lead": [.call("delegate", #"{"tasks":[{"title":"Look","instructions":"Read."}]}"#), .text("Done.")],
            "lead.helper-1": [.call("read", "{}"), .text("Looked.")]
        ])

        _ = try await run(client, observer: AgentLoopObserver(onDelegation: { await log.add($1) }))

        let events = await log.events
        guard events.count == 4,
              case .started(let runs) = events[0],
              case .toolStarted("lead.helper-1", let start) = events[1],
              case .toolCompleted("lead.helper-1", let trace) = events[2],
              case .finished(let run) = events[3]
        else {
            return XCTFail("unexpected events: \(events)")
        }
        XCTAssertEqual(runs.map(\.title), ["Look"])
        XCTAssertEqual(start.id, trace.id)
        XCTAssertEqual(run.toolCalls, 1)
        XCTAssertEqual(run.spend.usd, 2)
    }

    // MARK: - Going wrong

    func testAHelperOutOfRoundsReportsWhatItHas() async throws {
        let client = AgentScriptClient([
            "lead": [.call("delegate", #"{"tasks":[{"title":"Look","instructions":"Read."}]}"#), .text("Done.")],
            "lead.helper-1": [.call("read", "{}"), .call("read", "{}"), .call("read", "{}"), .text("Half of it.")]
        ])

        let result = try await run(client, delegation: AgentDelegation(maxRounds: 2))

        let entry = result.context.entries.first { $0.kind == .toolResult }
        XCTAssertEqual(entry?.delegation?.first?.outcome, .cutShort)
        XCTAssertEqual(entry?.delegation?.first?.report, "Half of it.")
        let last = await client.requests(from: "lead.helper-1").last
        XCTAssertTrue(last?.messages.last?.content?.contains("no rounds left") == true, "the late call wasn't run")
    }

    func testHelperRetriesOnlyItsFailedCompletion() async throws {
        let client = AgentScriptClient([
            "lead": [.call("delegate", Self.twoTasks), .text("Done.")],
            "lead.helper-1": [.fail, .text("Looked.")],
            "lead.helper-2": [.text("Changed.")]
        ])

        let result = try await run(client, retryPolicy: LLMRetryPolicy(maxRetries: 1, initialDelay: .zero))

        let entry = result.context.entries.first { $0.kind == .toolResult }
        XCTAssertEqual(entry?.delegation?.map(\.outcome), [.finished, .finished])
        let requests = await client.requests(from: "lead.helper-1")
        XCTAssertEqual(requests.map { $0.metadata?.round }, [1, 1])
        XCTAssertEqual(result.spend.calls, 4)
    }

    func testAFailedHelperDoesNotStopTheOthers() async throws {
        let client = AgentScriptClient([
            "lead": [.call("delegate", Self.twoTasks), .text("Done.")],
            "lead.helper-1": [.text("Looked.")],
            "lead.helper-2": [.call("write", "{}"), .fail]
        ])

        let result = try await run(client)

        let entry = result.context.entries.first { $0.kind == .toolResult }
        XCTAssertEqual(entry?.delegation?.map(\.outcome), [.finished, .failed])
        let content = entry?.message.content ?? ""
        XCTAssertTrue(content.hasPrefix("## 1. Look\nLooked."), content)
        XCTAssertTrue(content.contains("may have changed things"), content)
    }

    func testACallWhoseHelpersAllFailIsAnError() async throws {
        let client = AgentScriptClient(["lead": [.call("delegate", Self.twoTasks), .text("Done.")]])

        let result = try await run(client)

        let content = result.context.entries.first { $0.kind == .toolResult }?.message.content
        XCTAssertTrue(content?.hasPrefix("ERROR") == true)
    }

    func testBadArgumentsAreAnsweredWithoutHelpers() async throws {
        for arguments in [#"{}"#, #"{"tasks":[]}"#, #"{"tasks":[{"title":"No instructions"}]}"#] {
            let client = AgentScriptClient(["lead": [.call("delegate", arguments), .text("Done.")]])
            let result = try await run(client)
            let entry = result.context.entries.first { $0.kind == .toolResult }
            XCTAssertTrue(entry?.message.content?.hasPrefix("ERROR") == true, arguments)
            XCTAssertNil(entry?.delegation, arguments)
        }
    }

    func testABudgetHelpersSpendEndsTheTurn() async throws {
        let log = EventLog()
        let client = AgentScriptClient([
            "lead": [.call("delegate", Self.twoTasks), .text("Unreachable.")],
            "lead.helper-1": [.call("read", "{}")],
            "lead.helper-2": [.hang]
        ])
        let observer = AgentLoopObserver(
            onSpend: { await log.spend($0) >= 3 ? "Budget spent." : nil },
            onContextUpdate: { await log.add($0) }
        )

        do {
            _ = try await run(client, observer: observer)
            XCTFail("expected the budget to end the turn")
        } catch AgentLoopError.budgetExceeded(let reason) {
            XCTAssertEqual(reason, "Budget spent.")
        }
        let leadRequests = await client.requests(from: "lead").count
        XCTAssertEqual(leadRequests, 1)
        let kept = await log.contexts.last
        XCTAssertEqual(kept?.entries.last?.message.content, AgentContext.interruptedToolResult)
    }

    func testCancellingTheTurnCancelsItsHelpers() async throws {
        let client = AgentScriptClient([
            "lead": [.call("delegate", Self.twoTasks), .text("Unreachable.")],
            "lead.helper-1": [.hang],
            "lead.helper-2": [.hang]
        ])
        let turn = Task { try await run(client) }
        while await client.requests.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        turn.cancel()

        do {
            _ = try await turn.value
            XCTFail("expected cancellation")
        } catch AgentLoopError.cancelled {}
    }

    // MARK: - Keeping

    func testTheRecordIsSavedAndNeverSent() async throws {
        let client = AgentScriptClient([
            "lead": [.call("delegate", Self.twoTasks), .text("Done.")],
            "lead.helper-1": [.text("Looked.")],
            "lead.helper-2": [.text("Changed.")]
        ])
        let context = try await run(client).context

        let restored = try JSONDecoder().decode(AgentContext.self, from: JSONEncoder().encode(context))
        XCTAssertEqual(restored, context)
        let sent = try await XCTUnwrapAsync(await client.requests(from: "lead").last)
        let body = String(decoding: try JSONEncoder().encode(sent), as: UTF8.self)
        XCTAssertFalse(body.contains("lead.helper-1"), body)

        let old = Data(#"{"id":"e","kind":"user","message":{"role":"user","content":"Hi"},"state":{"active":{}}}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(ContextEntry.self, from: old).delegation)
    }

    func testGuidanceGoesBeforeSectionsThatChangeMoreOften() {
        var context = AgentContext([
            ContextSection(id: "role", kind: .instructions, stability: .fixed, text: "Role"),
            ContextSection(id: "memory", kind: .memory, stability: .session, text: "Memory"),
            ContextSection(id: "now", kind: .state, stability: .round, text: "Now")
        ])
        context.insertByStability(AgentDelegation().guidanceSection)
        XCTAssertEqual(context.sections.map(\.id), ["role", "delegation", "memory", "now"])
    }

    private func XCTUnwrapAsync<Value>(_ value: Value?) async throws -> Value {
        try XCTUnwrap(value)
    }
}
