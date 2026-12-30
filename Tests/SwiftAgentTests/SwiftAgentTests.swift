import XCTest
@testable import SwiftAgent

private actor MockAgentLLMClient: AgentLLMClient {
    private(set) var requests: [ChatCompletionRequest] = []

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        requests.append(request)
        if requests.count == 1 {
            return ChatCompletionResponse(
                choices: [
                    Choice(message: ChatMessage(
                        role: "assistant",
                        tool_calls: [
                            ToolCall(
                                id: "call-1",
                                type: "function",
                                function: FunctionCall(
                                    name: AgentSkill.loadToolName,
                                    arguments: #"{"skill":"build-workflow"}"#
                                )
                            )
                        ]
                    ))
                ],
                usage: Usage(total_tokens: 12, cost: 0.001)
            )
        }
        return ChatCompletionResponse(
            choices: [
                Choice(message: ChatMessage(role: "assistant", content: "Loaded skill and completed."))
            ],
            usage: Usage(total_tokens: 15, cost: 0.001)
        )
    }
}

private actor MockSummaryLLMClient: AgentLLMClient {
    let summaryText: String
    private(set) var requests: [ChatCompletionRequest] = []

    init(summaryText: String) {
        self.summaryText = summaryText
    }

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        requests.append(request)
        return ChatCompletionResponse(
            choices: [
                Choice(message: ChatMessage(role: "assistant", content: summaryText))
            ],
            usage: Usage(total_tokens: 25, cost: 0.002)
        )
    }
}

/// Answers turn rounds with one tool call, then a reply; answers anything
/// else (a compactor's own call) with a summary.
private actor AttributionLLMClient: AgentLLMClient {
    private(set) var requests: [ChatCompletionRequest] = []
    private var turnRounds = 0

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        requests.append(request)
        guard request.tools != nil else {
            return ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "summary"))])
        }
        turnRounds += 1
        if turnRounds == 1 {
            return ChatCompletionResponse(choices: [Choice(message: ChatMessage(
                role: "assistant",
                tool_calls: [ToolCall(id: "call-1", function: FunctionCall(name: "echo", arguments: "{}"))]
            ))])
        }
        return ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "done"))])
    }
}

/// Answers turn rounds with one tool call, then a reply, and summary requests,
/// which it tells by their purpose rather than by whether they carry tools,
/// with a summary.
private actor PurposeLLMClient: AgentLLMClient {
    private(set) var turnRequests: [ChatCompletionRequest] = []
    private(set) var summaryRequests: [ChatCompletionRequest] = []

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        guard request.metadata?.purpose != .compaction else {
            summaryRequests.append(request)
            return ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "summary"))])
        }
        turnRequests.append(request)
        if turnRequests.count == 1 {
            return ChatCompletionResponse(choices: [Choice(message: ChatMessage(
                role: "assistant",
                tool_calls: [ToolCall(id: "call-1", function: FunctionCall(name: "echo", arguments: "{}"))]
            ))])
        }
        return ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "done"))])
    }
}

/// Answers the first round with one malformed and one empty-argument call to
/// `echo`, then a reply.
private actor MalformedArgumentsLLMClient: AgentLLMClient {
    private(set) var requests: [ChatCompletionRequest] = []

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        requests.append(request)
        if requests.count == 1 {
            return ChatCompletionResponse(choices: [Choice(message: ChatMessage(
                role: "assistant",
                tool_calls: [
                    ToolCall(id: "call-bad", function: FunctionCall(name: "echo", arguments: #"{"text": "unterminated"#)),
                    ToolCall(id: "call-empty", function: FunctionCall(name: "echo", arguments: ""))
                ]
            ))])
        }
        return ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "done"))])
    }
}

private actor ScriptedLLMClient: AgentLLMClient {
    var responses: [ChatCompletionResponse]
    private(set) var requests: [ChatCompletionRequest] = []

    init(_ responses: [ChatCompletionResponse]) {
        self.responses = responses
    }

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        requests.append(request)
        if responses.isEmpty {
            return ChatCompletionResponse(choices: [])
        }
        return responses.removeFirst()
    }
}

/// Always returns a tool call so the loop keeps iterating until stopped.
private actor InfiniteToolLLMClient: AgentLLMClient {
    let usage: Usage?
    init(usage: Usage? = nil) { self.usage = usage }

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        ChatCompletionResponse(
            choices: [Choice(message: ChatMessage(
                role: "assistant",
                tool_calls: [ToolCall(id: "c", function: FunctionCall(name: "echo", arguments: "{}"))]
            ))],
            usage: usage
        )
    }
}

private struct EchoTool: AgentTool {
    let id = "echo"
    var definitions: [AgentToolDefinition] {
        [AgentToolDefinition(name: "echo", description: "Echo.", parameters: .object(["type": .string("object")]))]
    }
    func call(name: String, arguments: JSONValue) async throws -> String { "echoed" }
}

private struct ThrowingTool: AgentTool {
    struct CustomFailure: Error, CustomStringConvertible {
        var description: String { "boom" }
    }
    let id = "throwing"
    let cancelInstead: Bool
    var definitions: [AgentToolDefinition] {
        [AgentToolDefinition(name: "fail_tool", description: "Fails.", parameters: .object(["type": .string("object")]))]
    }
    func call(name: String, arguments: JSONValue) async throws -> String {
        if cancelInstead { throw CancellationError() }
        throw CustomFailure()
    }
}

private struct DefaultProtocolProvider: AgentToolProvider {
    let prompt: String
    func systemPrompt() async -> String { prompt }
    func availableTools() async -> [AgentToolDefinition] { [] }
    func execute(name: String, arguments: JSONValue) async throws -> String { "unavailable" }
}

/// Keeps listing `gone` after its tool went away, as a provider with a stale catalogue would.
private actor GoneToolProvider: AgentToolProvider {
    private(set) var executions = 0
    func systemPrompt() async -> String { "" }
    func availableTools() async -> [AgentToolDefinition] {
        ["echo", "gone"].map { AgentToolDefinition(name: $0, description: "", parameters: .object(["type": .string("object")])) }
    }
    func execute(name: String, arguments: JSONValue) async throws -> String {
        executions += 1
        throw AgentToolUnavailableError(name: name, reason: "The server stopped.")
    }
}

/// Makes one call of its own through the loop's client before every round.
private struct CallingCompactor: AgentContextCompactor {
    var spend: Spend = .zero
    func compact(_ messages: [ChatMessage]) -> [ChatMessage] { messages }
    func prepareTurn(messages: [ChatMessage], model: String, connection: LLMSnapshot,
                     llm: any AgentLLMClient) async throws -> AgentCompactionResult {
        _ = try await llm.complete(ChatCompletionRequest(model: model, messages: [ChatMessage(role: "user", content: "summarize")]),
                                   connection: connection)
        return AgentCompactionResult(canonicalMessages: messages, requestMessages: messages, spend: spend)
    }
}

final class SwiftAgentTests: XCTestCase {
    // MARK: - JSONValue, Wire Types, Spend & Pricing

    func testJSONValueRoundTrip() throws {
        let value: JSONValue = .object([
            "null": .null,
            "bool": .bool(true),
            "int": .int(3),
            "double": .double(4.5),
            "hello": .string("world"),
            "array": .array([.int(1), .bool(false)])
        ])
        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        XCTAssertEqual(decoded, value)

        XCTAssertEqual(decoded["hello"]?.stringValue, "world")
        XCTAssertNil(decoded["int"]?.stringValue)
        XCTAssertEqual(decoded["bool"]?.boolValue, true)
        XCTAssertNil(decoded["hello"]?.boolValue)
        XCTAssertEqual(decoded["int"]?.doubleValue, 3.0)
        XCTAssertEqual(decoded["double"]?.doubleValue, 4.5)
        XCTAssertNil(decoded["hello"]?.doubleValue)
        XCTAssertEqual(decoded["array"]?.arrayValue, [.int(1), .bool(false)])
        XCTAssertNil(decoded["hello"]?.arrayValue)
        XCTAssertNotNil(decoded.objectValue)
        XCTAssertNil(JSONValue.null.objectValue)
        XCTAssertNil(JSONValue.null["missing"])
        XCTAssertNil(JSONValue.parse("not valid json"))
    }

    func testJSONValueDisplayAndPrettyText() {
        XCTAssertEqual(JSONValue.null.displayText, "")
        XCTAssertEqual(JSONValue.bool(false).displayText, "false")
        XCTAssertEqual(JSONValue.int(42).displayText, "42")
        XCTAssertEqual(JSONValue.double(1.5).displayText, "1.5")
        XCTAssertEqual(JSONValue.string("raw").displayText, "raw")
        XCTAssertTrue(JSONValue.array([.int(1)]).displayText.contains("1"))
        XCTAssertTrue(JSONValue.object(["k": .string("a/b")]).displayText.contains("a/b"))

        XCTAssertEqual(JSONValue.array([]).prettyText(), "[]")
        XCTAssertEqual(JSONValue.object([:]).prettyText(), "{}")
        XCTAssertEqual(JSONValue.double(.infinity).prettyText(), "null")
        XCTAssertEqual(JSONValue.double(10.0).prettyText(), "10")
        XCTAssertEqual(JSONValue.double(10.25).prettyText(), "10.25")

        let escaped = JSONValue.string("quote:\" slash:\\ nl:\n cr:\r tab:\t ctrl:\u{0007}").prettyText()
        XCTAssertEqual(escaped, #""quote:\" slash:\\ nl:\n cr:\r tab:\t ctrl:\u0007""#)

        let ordered = JSONValue.object([
            "z": .int(1),
            "a": .array([.null, .bool(true), .bool(false)]),
            "m": .string("first")
        ]).prettyText(keyOrder: ["m", "missing"])
        let expected = """
        {
          "m": "first",
          "a": [
            null,
            true,
            false
          ],
          "z": 1
        }
        """
        XCTAssertEqual(ordered, expected)
    }

    func testSpendAndPricingCalculations() {
        XCTAssertTrue(Spend.zero.isEmpty)
        XCTAssertEqual(Spend.zero.tokensText, "—")
        XCTAssertEqual(Spend.zero.costText, "—")

        let unpriced = Pricing.spend(model: "unknown", usage: Usage(prompt_tokens: 100, completion_tokens: 50), prices: [:])
        XCTAssertTrue(unpriced.flyingBlind)
        XCTAssertFalse(unpriced.priced)
        XCTAssertEqual(unpriced.totalTokens, 150)
        XCTAssertEqual(unpriced.costText, "—")
        XCTAssertFalse(unpriced.tokensText.isEmpty)

        let reported = Pricing.spend(model: "m", usage: Usage(total_tokens: 1200, cost: 0.00042), prices: [:])
        XCTAssertTrue(reported.priced)
        XCTAssertFalse(reported.flyingBlind)
        XCTAssertEqual(reported.costText, "$0.00042")

        let prices: [String: ModelPrice] = [
            "openai/gpt-4o": ModelPrice(inputPer1M: 2.0, outputPer1M: 8.0),
            "zero-model": ModelPrice(inputPer1M: 0, outputPer1M: 0)
        ]
        XCTAssertFalse(prices["zero-model"]!.isSet)
        XCTAssertNotNil(Pricing.lookup(model: "openai/gpt-4o", in: prices))
        XCTAssertNotNil(Pricing.lookup(model: "OPENAI/GPT-4O", in: prices))
        XCTAssertNotNil(Pricing.lookup(model: "gpt-4o", in: prices))
        XCTAssertNotNil(Pricing.lookup(model: "other-org/gpt-4o", in: prices))
        XCTAssertNil(Pricing.lookup(model: "claude-3", in: prices))

        let splitSpend = Pricing.spend(
            model: "gpt-4o",
            usage: Usage(prompt_tokens: 500_000, completion_tokens: 250_000),
            prices: prices
        )
        XCTAssertEqual(splitSpend.usd, 3.0, accuracy: 1e-9)
        XCTAssertEqual(splitSpend.costText, "$3.000")

        let totalOnlySpend = Pricing.spend(
            model: "gpt-4o",
            usage: Usage(total_tokens: 1_000_000),
            prices: prices
        )
        XCTAssertEqual(totalOnlySpend.usd, 2.0, accuracy: 1e-9)

        var accumulated = Spend.zero
        accumulated += splitSpend
        let combined = Spend.sum([accumulated, unpriced])
        XCTAssertEqual(combined.calls, 2)
        XCTAssertEqual(combined.unpricedCalls, 1)
        XCTAssertTrue(combined.priced)
        XCTAssertFalse(combined.flyingBlind)
    }

    func testErrorDescriptionsAndWireModels() {
        XCTAssertTrue(LLMError.notConfigured.description.contains("not set"))
        XCTAssertTrue(LLMError.badURL.description.contains("Invalid LLM base URL"))
        XCTAssertEqual(LLMError.api(429, "Rate limit").description, "LLM error 429: Rate limit")
        XCTAssertEqual(LLMError.badResponse("").description, "Malformed response from the LLM endpoint.")
        XCTAssertEqual(LLMError.badResponse("bad json").description, "Malformed response from the LLM endpoint: bad json")

        XCTAssertEqual(AgentLoopError.cancelled.description, "Cancelled.")
        XCTAssertEqual(AgentLoopError.budgetExceeded("Cap hit").description, "Cap hit")
        XCTAssertEqual(AgentLoopError.emptyResponse.description, "The model returned an empty response.")

        let trace = ToolCallTrace(name: "t", argsSummary: "a", resultSummary: "r", ms: "0.1s")
        XCTAssertEqual(trace.name, "t")
        XCTAssertEqual(LLMProvider.allCases, [.agentPortal, .openAICompatible])
        XCTAssertTrue(UsageRequest().include)
    }

    // MARK: - Skills & Tool Providers

    func testAgentSkillToolLoadsSkillAndListsAvailableSkills() async throws {
        let emptyTool = AgentSkillTool(skills: [])
        XCTAssertTrue(emptyTool.definitions.isEmpty)
        XCTAssertEqual(AgentSkill.systemPromptSection(for: []), "")

        let skill1 = AgentSkill(
            id: "build-workflow",
            name: "Building Workflows",
            description: "How to build workflows.",
            instructions: "Step 1: Add nodes.\nStep 2: Add edges."
        )
        let duplicateSkill = AgentSkill(
            id: "build-workflow",
            name: "Duplicate",
            description: "Ignored duplicate id.",
            instructions: "Ignored."
        )
        let tool = AgentSkillTool(skills: [skill1, duplicateSkill])
        XCTAssertEqual(tool.id, "skill_loader")
        XCTAssertEqual(tool.definitions.map(\.name), [AgentSkill.loadToolName])
        XCTAssertEqual(tool.definitions.first?.id, AgentSkill.loadToolName)

        let loadedByID = try await tool.call(
            name: AgentSkill.loadToolName,
            arguments: .object(["skill": .string("build-workflow")])
        )
        XCTAssertTrue(loadedByID.contains("Step 1: Add nodes."))

        let loadedByCaseInsensitiveName = try await tool.call(
            name: AgentSkill.loadToolName,
            arguments: .object(["skill": .string("  building workflows ")])
        )
        XCTAssertTrue(loadedByCaseInsensitiveName.contains("Step 1: Add nodes."))

        let wrongToolName = try await tool.call(name: "other_tool", arguments: .object([:]))
        XCTAssertTrue(wrongToolName.contains("unknown skill tool 'other_tool'"))

        let emptySkillArg = try await tool.call(name: AgentSkill.loadToolName, arguments: .object(["skill": .string("   ")]))
        XCTAssertTrue(emptySkillArg.contains("`skill` is required"))

        let missing = try await tool.call(
            name: AgentSkill.loadToolName,
            arguments: .object(["skill": .string("unknown")])
        )
        XCTAssertTrue(missing.contains("Error: unknown skill"))
    }

    func testStaticAndDefaultAgentToolProviders() async throws {
        let skill = AgentSkill(id: "s1", name: "Skill 1", description: "Desc", instructions: "Body")
        var staticProvider = StaticAgentToolProvider(systemPrompt: "Initial", tools: [EchoTool()], skills: [skill])
        XCTAssertEqual(staticProvider.baseSystemPrompt, "Initial")
        staticProvider.baseSystemPrompt = "Updated"
        let currentPrompt = await staticProvider.systemPrompt()
        XCTAssertEqual(currentPrompt, "Updated")

        let echoOut = try await staticProvider.execute(name: "echo", arguments: .object([:]))
        XCTAssertEqual(echoOut, "echoed")
        let skillOut = try await staticProvider.execute(name: AgentSkill.loadToolName, arguments: .object(["skill": .string("s1")]))
        XCTAssertTrue(skillOut.contains("Body"))
        let unknownOut = try await staticProvider.execute(name: "nonexistent", arguments: .object([:]))
        XCTAssertEqual(unknownOut, "ERROR: nonexistent is not an available tool.")

        let defaultProvider = DefaultProtocolProvider(prompt: "Default prompt")
        let defaultCtx = await defaultProvider.context()
        XCTAssertEqual(defaultCtx.render(), "Default prompt")
        let defaultSkills = await defaultProvider.availableSkills()
        XCTAssertTrue(defaultSkills.isEmpty)
    }

    // MARK: - AgentLoop

    func testAgentLoopProgressiveDisclosureLoadsSkillInConversationalTurn() async throws {
        let skill = AgentSkill(
            id: "build-workflow",
            name: "Building Workflows",
            description: "How to build workflows.",
            instructions: "Use add_node and add_edge."
        )
        let provider = StaticAgentToolProvider(
            systemPrompt: "Base system prompt.",
            tools: [],
            skills: [skill]
        )
        let llm = MockAgentLLMClient()
        let result = try await AgentLoop.runConversationalTurn(
            history: [ChatMessage(role: "system", content: "Old system prompt to strip")],
            userPrompt: "Help me build a workflow",
            model: "test-model",
            temperature: 0.2,
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test", requestProviderCost: true),
            llm: llm,
            provider: provider
        )

        XCTAssertEqual(result.reply, "Loaded skill and completed.")
        XCTAssertEqual(result.toolCalls.map(\.name), [AgentSkill.loadToolName])
        let requests = await llm.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.first?.usage?.include, true)
        let firstSystem = requests.first?.messages.first?.content ?? ""
        XCTAssertTrue(firstSystem.contains("Base system prompt."))
        XCTAssertTrue(firstSystem.contains("`build-workflow`"))
        XCTAssertFalse(firstSystem.contains("Use add_node and add_edge."))

        let toolResultMessage = requests.last?.messages.first(where: { $0.role == "tool" })?.content ?? ""
        XCTAssertTrue(toolResultMessage.contains("Use add_node and add_edge."))
    }

    func testAgentLoopDoesNotResendASkillTheConversationStillHolds() async throws {
        let skill = AgentSkill(
            id: "build-workflow",
            name: "Building Workflows",
            description: "How to build workflows.",
            instructions: "Use add_node and add_edge."
        )
        let tool = AgentSkillTool(skills: [skill])
        let loadArguments: JSONValue = .object(["skill": .string(skill.id)])
        let earlierLoad = try await tool.call(name: AgentSkill.loadToolName, arguments: loadArguments)
        let history = [
            ChatMessage(role: "user", content: "Build a workflow"),
            ChatMessage(role: "assistant", tool_calls: [
                ToolCall(id: "earlier", function: FunctionCall(name: AgentSkill.loadToolName, arguments: #"{"skill":"build-workflow"}"#))
            ]),
            ChatMessage(role: "tool", content: earlierLoad, tool_call_id: "earlier", name: AgentSkill.loadToolName),
            ChatMessage(role: "assistant", content: "Built."),
        ]
        XCTAssertEqual(AgentSkillTool.loadedSkillIDs(in: history), [skill.id])
        XCTAssertEqual(AgentSkillTool.loadedSkillIDs(in: [history[0], history[3]]), [])

        func loadAgain(after history: [ChatMessage]) async throws -> String {
            let llm = ScriptedLLMClient([
                ChatCompletionResponse(choices: [Choice(message: ChatMessage(
                    role: "assistant",
                    tool_calls: [
                        ToolCall(id: "again", function: FunctionCall(name: AgentSkill.loadToolName, arguments: #"{"skill":"build-workflow"}"#))
                    ]
                ))]),
                ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "done"))])
            ])
            let result = try await AgentLoop.runConversationalTurn(
                history: history,
                userPrompt: "Build another",
                model: "test-model",
                connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
                llm: llm,
                provider: StaticAgentToolProvider(systemPrompt: "", tools: [], skills: [skill])
            )
            return result.messages.last(where: { $0.tool_call_id == "again" })?.content ?? ""
        }

        // Still in the conversation: the agent is pointed at its copy.
        let repeated = try await loadAgain(after: history)
        XCTAssertTrue(repeated.contains("already loaded"))
        XCTAssertFalse(repeated.contains("Use add_node and add_edge."))

        // Folded away (here, never there): the whole text is sent.
        let fresh = try await loadAgain(after: [history[0], history[3]])
        XCTAssertTrue(fresh.contains("Use add_node and add_edge."))
    }

    func testAgentLoopReportsMalformedToolArgumentsWithoutRunningTool() async throws {
        let llm = MalformedArgumentsLLMClient()
        let result = try await AgentLoop.runConversationalTurn(
            history: [],
            userPrompt: "Echo something",
            model: "test-model",
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: StaticAgentToolProvider(systemPrompt: "", tools: [EchoTool()])
        )

        XCTAssertEqual(result.reply, "done")
        let toolResults = Dictionary(uniqueKeysWithValues: result.messages
            .filter { $0.role == "tool" }
            .map { ($0.tool_call_id ?? "", $0.content ?? "") })
        let bad = toolResults["call-bad"] ?? ""
        XCTAssertTrue(bad.hasPrefix("ERROR:"))
        XCTAssertTrue(bad.contains("not valid JSON"))
        XCTAssertTrue(bad.contains("unterminated"))
        XCTAssertEqual(toolResults["call-empty"], "echoed")
    }

    func testAgentLoopHandlesUnavailableAndThrowingToolsAndObserverCallbacks() async throws {
        let llm = ScriptedLLMClient([
            ChatCompletionResponse(choices: [Choice(message: ChatMessage(
                role: "assistant",
                tool_calls: [
                    ToolCall(id: "c1", function: FunctionCall(name: "namespace__fail_tool", arguments: "{}")),
                    ToolCall(id: "c2", function: FunctionCall(name: "not_allowed", arguments: "{}"))
                ]
            ))]),
            ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "  recovered \n"))])
        ])
        let provider = StaticAgentToolProvider(
            systemPrompt: "",
            tools: [
                AgentToolWrapper(name: "namespace__fail_tool", tool: ThrowingTool(cancelInstead: false))
            ]
        )

        actor Recorder {
            var started: [String] = []
            var completed: [ToolCallTrace] = []
            var spends: [Spend] = []
            func recordStart(_ name: String) { started.append(name) }
            func recordComplete(_ trace: ToolCallTrace) { completed.append(trace) }
            func recordSpend(_ spend: Spend) { spends.append(spend) }
        }
        let recorder = Recorder()
        let observer = AgentLoopObserver(
            checkBudget: { nil },
            onSpend: { spend in await recorder.recordSpend(spend); return nil },
            onToolCallStart: { name, _ in await recorder.recordStart(name) },
            onToolCallComplete: { trace in await recorder.recordComplete(trace) }
        )

        let result = try await AgentLoop.runConversationalTurn(
            history: [],
            userPrompt: "Test errors",
            model: "test-model",
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: provider,
            observer: observer
        )

        XCTAssertEqual(result.reply, "recovered")
        let started = await recorder.started
        let completed = await recorder.completed
        let spends = await recorder.spends
        XCTAssertEqual(started, ["namespace__fail_tool", "not_allowed"])
        XCTAssertEqual(completed.map(\.name), ["fail_tool", "not_allowed"])
        XCTAssertEqual(spends.count, 2)

        let toolMessages = result.messages.filter { $0.role == "tool" }
        XCTAssertEqual(toolMessages.count, 2)
        XCTAssertEqual(completed.map(\.result), toolMessages.map(\.content))
        XCTAssertEqual(result.toolCalls, completed)
        XCTAssertTrue(toolMessages[0].content?.contains("ERROR: boom") == true)
        XCTAssertTrue(toolMessages[1].content?.contains("is not available in the current view") == true)
    }

    func testAgentLoopWithdrawsToolsTheProviderReportsGone() async throws {
        let call = { (id: String) in
            ChatCompletionResponse(choices: [Choice(message: ChatMessage(
                role: "assistant",
                tool_calls: [ToolCall(id: id, function: FunctionCall(name: "gone", arguments: "{}"))]
            ))])
        }
        let llm = ScriptedLLMClient([
            call("c1"),
            call("c2"),
            ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "done"))])
        ])
        let provider = GoneToolProvider()

        let result = try await AgentLoop.runConversationalTurn(
            history: [],
            userPrompt: "Use the tool",
            model: "test-model",
            compaction: AgentCompactionStrategy.none,
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: provider
        )

        let requests = await llm.requests
        XCTAssertEqual(requests.map { $0.tools?.map(\.function.name) ?? [] }, [["echo", "gone"], ["echo"], ["echo"]])
        let executions = await provider.executions
        XCTAssertEqual(executions, 1)
        let toolMessages = result.messages.filter { $0.role == "tool" }
        XCTAssertEqual(toolMessages.map(\.content), [
            "ERROR: Tool 'gone' is no longer available: The server stopped. It has been removed from your tools.",
            "ERROR: Tool 'gone' is no longer available. It has been removed from your tools."
        ])
    }

    func testAgentLoopErrorConditionsAndBudgetEnforcement() async throws {
        let conn = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")
        let provider = StaticAgentToolProvider(systemPrompt: "", tools: [EchoTool()])

        // 1. Empty choices -> AgentLoopError.emptyResponse
        do {
            _ = try await AgentLoop.runConversationalTurn(
                history: [],
                userPrompt: "Hi",
                model: "m",
                connection: conn,
                llm: ScriptedLLMClient([ChatCompletionResponse(choices: [])]),
                provider: provider
            )
            XCTFail("Expected emptyResponse")
        } catch let error as AgentLoopError {
            if case .emptyResponse = error {} else { XCTFail("Unexpected \(error)") }
        }

        // 2. checkBudget callback -> budgetExceeded
        do {
            _ = try await AgentLoop.runConversationalTurn(
                history: [],
                userPrompt: "Hi",
                model: "m",
                connection: conn,
                llm: ScriptedLLMClient([]),
                provider: provider,
                observer: AgentLoopObserver(checkBudget: { "Pre-round budget exceeded" })
            )
            XCTFail("Expected budgetExceeded")
        } catch let error as AgentLoopError {
            XCTAssertEqual(error.description, "Pre-round budget exceeded")
        }

        // 3. Compaction onSpend callback -> budgetExceeded
        do {
            _ = try await AgentLoop.runConversationalTurn(
                history: [],
                userPrompt: "Hi",
                model: "m",
                compaction: CallingCompactor(spend: Spend(totalTokens: 10, usd: 0.01, calls: 1, unpricedCalls: 0)),
                connection: conn,
                llm: AttributionLLMClient(),
                provider: provider,
                observer: AgentLoopObserver(onSpend: { _ in "Compaction budget exceeded" })
            )
            XCTFail("Expected budgetExceeded")
        } catch let error as AgentLoopError {
            XCTAssertEqual(error.description, "Compaction budget exceeded")
        }

        // 4. Turn response onSpend callback -> budgetExceeded
        do {
            _ = try await AgentLoop.runConversationalTurn(
                history: [],
                userPrompt: "Hi",
                model: "m",
                connection: conn,
                llm: ScriptedLLMClient([ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "ok"))])]),
                provider: provider,
                observer: AgentLoopObserver(onSpend: { _ in "Turn spend cap reached" })
            )
            XCTFail("Expected budgetExceeded")
        } catch let error as AgentLoopError {
            XCTAssertEqual(error.description, "Turn spend cap reached")
        }

        // 5. Without maxIterations a turn has no round limit, even when its model reports no cost
        let rounds = (0..<150).map { index in
            ChatCompletionResponse(choices: [Choice(message: ChatMessage(
                role: "assistant",
                tool_calls: [ToolCall(id: "c\(index)", function: FunctionCall(name: "echo", arguments: "{}"))]
            ))])
        }
        let reply = ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "Done."))])
        let long = try await AgentLoop.runConversationalTurn(
            history: [],
            userPrompt: "Take your time",
            model: "unpriced-model",
            connection: conn,
            llm: ScriptedLLMClient(rounds + [reply]),
            provider: provider
        )
        XCTAssertEqual(long.reply, "Done.")
        XCTAssertEqual(long.toolCalls.count, 150)

        // 5b. maxIterations caps an unpriced turn that has a budget observer
        do {
            _ = try await AgentLoop.runConversationalTurn(
                history: [],
                userPrompt: "Loop forever",
                model: "unpriced-model",
                maxIterations: 3,
                compaction: CallingCompactor(spend: Spend(totalTokens: 10, usd: 0.01, calls: 1, unpricedCalls: 0)),
                connection: conn,
                llm: InfiniteToolLLMClient(),
                provider: provider,
                observer: AgentLoopObserver(onSpend: { _ in nil })
            )
            XCTFail("Expected iteration limit budgetExceeded")
        } catch let error as AgentLoopError {
            XCTAssertTrue(error.description.contains("Stopped after 3 rounds"))
        }

        // 5c. maxIterations caps a priced turn without a budget observer
        do {
            _ = try await AgentLoop.runConversationalTurn(
                history: [],
                userPrompt: "Loop forever with cost",
                model: "priced-model",
                maxIterations: 4,
                connection: conn,
                llm: InfiniteToolLLMClient(usage: Usage(total_tokens: 10, cost: 0.001)),
                provider: provider
            )
            XCTFail("Expected iteration limit budgetExceeded")
        } catch let error as AgentLoopError {
            XCTAssertTrue(error.description.contains("Stopped after 4 rounds"))
        }

        // 6. CancellationError from tool propagates out of loop
        do {
            _ = try await AgentLoop.runConversationalTurn(
                history: [],
                userPrompt: "Cancel",
                model: "m",
                connection: conn,
                llm: ScriptedLLMClient([ChatCompletionResponse(choices: [Choice(message: ChatMessage(
                    role: "assistant",
                    tool_calls: [ToolCall(id: "c1", function: FunctionCall(name: "fail_tool", arguments: "{}"))]
                ))])]),
                provider: StaticAgentToolProvider(systemPrompt: "", tools: [ThrowingTool(cancelInstead: true)])
            )
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }
    }

    func testAgentLoopFormattingHelpers() {
        XCTAssertEqual(AgentLoop.shortToolName("workbench__open_file"), "open_file")
        XCTAssertEqual(AgentLoop.shortToolName("simple_tool"), "simple_tool")
        XCTAssertEqual(AgentLoop.summarize("  hello   \n  world  ", limit: 20), "hello world")
        XCTAssertEqual(AgentLoop.summarize("hello world", limit: 5), "hello…")
        XCTAssertEqual(AgentLoop.formatDuration(.milliseconds(1500)), "1.5s")
    }

    // MARK: - Compaction Strategies

    func testObservationMaskingMasksTurnsOlderThanWindow() {
        var messages: [ChatMessage] = [
            ChatMessage(role: "user", content: "Inspect the repo")
        ]

        // Create 4 tool-calling turns (turns 0, 1, 2, 3)
        for i in 0..<4 {
            messages.append(ChatMessage(
                role: "assistant",
                content: "Thinking turn \(i)",
                tool_calls: [
                    ToolCall(
                        id: "call-\(i)",
                        type: "function",
                        function: FunctionCall(name: "read_file", arguments: #"{"path":"file_\#(i).swift"}"#)
                    )
                ]
            ))
            messages.append(ChatMessage(
                role: "tool",
                content: "Line 1 of file \(i)\nLine 2 of file \(i)\nLine 3 of file \(i)",
                tool_call_id: "call-\(i)",
                name: "read_file"
            ))
        }

        // Window M = 2 should mask turns 0 and 1, and preserve turns 2 and 3.
        let strategy = AgentCompactionStrategy.observationMasking(window: 2)
        let compacted = strategy.compact(messages)

        XCTAssertEqual(compacted.count, messages.count)
        XCTAssertEqual(compacted[0].content, "Inspect the repo")
        for i in 0..<4 {
            let assistantMsg = compacted[1 + i * 2]
            XCTAssertEqual(assistantMsg.content, "Thinking turn \(i)")
            XCTAssertEqual(assistantMsg.tool_calls?.first?.id, "call-\(i)")
        }

        // Turn 0 and Turn 1 tool observations are masked
        XCTAssertEqual(compacted[2].content, "Previous 3 lines omitted for brevity.")
        XCTAssertEqual(compacted[4].content, "Previous 3 lines omitted for brevity.")

        // Turn 2 and Turn 3 tool observations are preserved in full
        XCTAssertEqual(compacted[6].content, "Line 1 of file 2\nLine 2 of file 2\nLine 3 of file 2")
        XCTAssertEqual(compacted[8].content, "Line 1 of file 3\nLine 2 of file 3\nLine 3 of file 3")
    }

    func testObservationMaskingWithAStepMovesItsBoundaryOnlyEveryStepTurns() {
        func conversation(turns: Int) -> [ChatMessage] {
            var messages = [ChatMessage(role: "user", content: "Inspect the repo")]
            for i in 0..<turns {
                messages.append(ChatMessage(
                    role: "assistant",
                    tool_calls: [ToolCall(id: "call-\(i)", type: "function", function: FunctionCall(name: "read_file", arguments: "{}"))]
                ))
                let output = String(repeating: "A long line of file \(i) that is worth masking.\n", count: 4)
                messages.append(ChatMessage(role: "tool", content: output, tool_call_id: "call-\(i)", name: "read_file"))
            }
            return messages
        }
        func maskedTurns(_ messages: [ChatMessage]) -> Int {
            messages.filter { $0.role == "tool" && $0.content?.hasPrefix("Previous") == true }.count
        }
        let compactor = ObservationMaskingCompactor(window: 2, step: 3)

        // Two to four turns past the window stay whole; the boundary jumps three turns at a time.
        XCTAssertEqual(maskedTurns(compactor.compact(conversation(turns: 4))), 0)
        XCTAssertEqual(maskedTurns(compactor.compact(conversation(turns: 5))), 3)
        XCTAssertEqual(maskedTurns(compactor.compact(conversation(turns: 7))), 3)
        XCTAssertEqual(maskedTurns(compactor.compact(conversation(turns: 8))), 6)

        // Between jumps a longer conversation starts with exactly the messages the shorter one was sent.
        let earlier = compactor.compact(conversation(turns: 6))
        let later = compactor.compact(conversation(turns: 7))
        XCTAssertEqual(Array(later.prefix(earlier.count)), earlier)
    }

    func testObservationMaskingConfigSavedBeforeStepsDecodesAsMovingEveryTurn() throws {
        let saved = #"{"window":4,"minCharactersToMask":10,"exemptToolNames":["load_skill"]}"#
        let config = try JSONDecoder().decode(ObservationMaskingConfig.self, from: Data(saved.utf8))
        XCTAssertEqual(config, ObservationMaskingConfig(window: 4, minCharactersToMask: 10, step: 1))
        let roundTripped = try JSONDecoder().decode(
            ObservationMaskingConfig.self,
            from: JSONEncoder().encode(ObservationMaskingConfig(window: 8, step: 8))
        )
        XCTAssertEqual(roundTripped.step, 8)
    }

    func testUsageReadsCachedPromptTokensAndSpendCarriesThem() throws {
        let wire = #"{"prompt_tokens":1000,"completion_tokens":20,"total_tokens":1020,"prompt_tokens_details":{"cached_tokens":800}}"#
        let usage = try JSONDecoder().decode(Usage.self, from: Data(wire.utf8))
        XCTAssertEqual(usage.cachedPromptTokens, 800)

        let spend = Pricing.spend(model: "m", usage: usage, prices: [:])
        XCTAssertEqual(spend.cachedPromptTokens, 800)
        XCTAssertEqual((spend + spend).cachedPromptTokens, 1_600)

        // Spend saved before cached tokens were counted still loads.
        let saved = #"{"promptTokens":5,"completionTokens":1,"totalTokens":6,"usd":0.5,"calls":1,"unpricedCalls":0}"#
        let old = try JSONDecoder().decode(Spend.self, from: Data(saved.utf8))
        XCTAssertEqual(old, Spend(promptTokens: 5, completionTokens: 1, totalTokens: 6, usd: 0.5, calls: 1, unpricedCalls: 0))
    }

    func testObservationMaskingGroupsParallelToolCallsInSameTurnAndExemptsSkills() {
        let messages: [ChatMessage] = [
            ChatMessage(role: "user", content: "Run checks"),
            // Turn 0: 2 parallel tool calls + 1 load_skill call
            ChatMessage(
                role: "assistant",
                content: "Calling multiple tools",
                tool_calls: [
                    ToolCall(id: "c1", function: FunctionCall(name: "read_a", arguments: "{}")),
                    ToolCall(id: "c2", function: FunctionCall(name: "read_b", arguments: "{}")),
                    ToolCall(id: "c3", function: FunctionCall(name: AgentSkill.loadToolName, arguments: "{}"))
                ]
            ),
            ChatMessage(role: "tool", content: "Detailed output line A1 from read_a\nDetailed output line A2 from read_a", tool_call_id: "c1", name: "read_a"),
            ChatMessage(role: "tool", content: "Detailed single-line output B1 from read_b that exceeds placeholder", tool_call_id: "c2", name: "read_b"),
            ChatMessage(role: "tool", content: "Skill instructions that stay unmasked even when exceeding placeholder length", tool_call_id: "c3", name: AgentSkill.loadToolName),
            // Turn 1: latest turn
            ChatMessage(
                role: "assistant",
                content: "Calling final tool",
                tool_calls: [
                    ToolCall(id: "c4", function: FunctionCall(name: "read_c", arguments: "{}"))
                ]
            ),
            ChatMessage(role: "tool", content: "Output C1\nOutput C2", tool_call_id: "c4", name: "read_c")
        ]

        // With window = 1, Turn 0 is older than window, Turn 1 is within window.
        let compacted = AgentCompactionStrategy.observationMasking(window: 1).compact(messages)

        // Both read_a and read_b in Turn 0 are masked
        XCTAssertEqual(compacted[2].content, "Previous 2 lines omitted for brevity.")
        XCTAssertEqual(compacted[3].content, "Previous 1 line omitted for brevity.")
        // load_skill in Turn 0 is exempt and stays intact
        XCTAssertEqual(compacted[4].content, "Skill instructions that stay unmasked even when exceeding placeholder length")
        // Turn 1 tool output is within the window and stays intact
        XCTAssertEqual(compacted[6].content, "Output C1\nOutput C2")
    }

    func testObservationMaskingEdgeCasesAndNeverExpandsShortOutputs() {
        let defaultCompactor = ObservationMaskingCompactor(window: 1)
        XCTAssertTrue(defaultCompactor.compact([]).isEmpty)

        // Default compactor (minCharactersToMask == 0) still refuses to replace tiny outputs with a longer placeholder.
        let tinyMessages: [ChatMessage] = [
            ChatMessage(role: "assistant", tool_calls: [ToolCall(id: "t0", function: FunctionCall(name: "ping", arguments: "{}"))]),
            ChatMessage(role: "tool", content: "ok", tool_call_id: "t0", name: "ping"),
            ChatMessage(role: "assistant", tool_calls: [ToolCall(id: "t1", function: FunctionCall(name: "ping", arguments: "{}"))]),
            ChatMessage(role: "tool", content: "pong", tool_call_id: "t1", name: "ping")
        ]
        XCTAssertEqual(defaultCompactor.compact(tinyMessages)[1].content, "ok")

        // Orphan tool message at start + custom minCharactersToMask threshold
        let thresholdCompactor = ObservationMaskingCompactor(window: 1, minCharactersToMask: 50)
        let messages: [ChatMessage] = [
            ChatMessage(role: "tool", content: String(repeating: "x", count: 45), tool_call_id: "orphan-1", name: "t"),
            ChatMessage(role: "tool", content: String(repeating: "y", count: 80), tool_call_id: "orphan-2", name: "t"),
            ChatMessage(
                role: "assistant",
                tool_calls: [ToolCall(id: "last", function: FunctionCall(name: "t", arguments: "{}"))]
            ),
            ChatMessage(role: "tool", content: "latest output", tool_call_id: "last", name: "t")
        ]
        let result = thresholdCompactor.compact(messages)
        // 45 chars is > placeholder (36 chars) but <= minCharactersToMask (50) -> kept
        XCTAssertEqual(result[0].content, String(repeating: "x", count: 45))
        // 80 chars is > minCharactersToMask (50) and > placeholder -> masked
        XCTAssertEqual(result[1].content, "Previous 1 line omitted for brevity.")
    }

    func testAgentLoopAppliesCompactionToRequestsWhilePreservingCanonicalHistory() async throws {
        let priorHistory: [ChatMessage] = [
            ChatMessage(role: "user", content: "Earlier prompt"),
            ChatMessage(
                role: "assistant",
                content: "Step 0",
                tool_calls: [ToolCall(id: "old-1", function: FunctionCall(name: "inspect", arguments: "{}"))]
            ),
            ChatMessage(
                role: "tool",
                content: "Old observation line 1\nOld observation line 2\nOld observation line 3",
                tool_call_id: "old-1",
                name: "inspect"
            ),
            ChatMessage(role: "assistant", content: "Done with earlier prompt")
        ]

        let provider = StaticAgentToolProvider(systemPrompt: "System", tools: [], skills: [])
        let llm = MockAgentLLMClient()

        // Using window = 0 masks all prior tool observations in LLM requests
        let result = try await AgentLoop.runConversationalTurn(
            history: priorHistory,
            userPrompt: "Follow up",
            model: "test-model",
            temperature: 0.2,
            compaction: AgentCompactionStrategy.observationMasking(window: 0),
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: provider
        )

        let requests = await llm.requests
        let sentToolMsg = requests.first?.messages.first(where: { $0.tool_call_id == "old-1" })
        XCTAssertEqual(sentToolMsg?.content, "Previous 3 lines omitted for brevity.")

        // Canonical history returned in AgentTurnResult retains the full unmasked content
        let canonicalToolMsg = result.messages.first(where: { $0.tool_call_id == "old-1" })
        XCTAssertEqual(canonicalToolMsg?.content, "Old observation line 1\nOld observation line 2\nOld observation line 3")
    }

    func testLLMSummaryTriggersAtThresholdAndPreservesTailTurns() async throws {
        var messages: [ChatMessage] = [
            ChatMessage(role: "user", content: "Original user goal")
        ]
        // 3 tool-calling turns (turns 0, 1, 2)
        for i in 0..<3 {
            messages.append(ChatMessage(
                role: "assistant",
                content: "Step \(i)",
                tool_calls: [ToolCall(id: "call-\(i)", function: FunctionCall(name: "tool_\(i)", arguments: "{}"))]
            ))
            messages.append(ChatMessage(
                role: "tool",
                content: "Detailed output for turn \(i)",
                tool_call_id: "call-\(i)",
                name: "tool_\(i)"
            ))
        }

        let summaryLLM = MockSummaryLLMClient(summaryText: "<COMPLETED>Finished steps 0 and 1</COMPLETED>")
        let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")

        // With N = 3, M = 1 (threshold = 4), 3 turns should NOT trigger summarization yet.
        let belowThreshold = try await AgentCompactionStrategy.llmSummary(
            accumulateTurns: 3,
            tailTurns: 1
        ).prepareTurn(messages: messages, model: "agent-model", connection: connection, llm: summaryLLM)

        let requestsBefore = await summaryLLM.requests
        XCTAssertEqual(requestsBefore.count, 0)
        XCTAssertEqual(belowThreshold.canonicalMessages.count, messages.count)
        XCTAssertTrue(belowThreshold.spend.isEmpty)

        // With N = 2, M = 1 (threshold = 3), 3 turns SHOULD trigger summarization of turns 0 and 1,
        // while keeping the original user goal and turn 2 intact.
        let summarized = try await AgentCompactionStrategy.llmSummary(
            accumulateTurns: 2,
            tailTurns: 1,
            summarizerModel: "summarizer-mini"
        ).prepareTurn(messages: messages, model: "agent-model", connection: connection, llm: summaryLLM)

        let requestsAfter = await summaryLLM.requests
        XCTAssertEqual(requestsAfter.count, 1)
        XCTAssertEqual(requestsAfter.first?.model, "summarizer-mini")
        XCTAssertEqual(requestsAfter.first?.temperature, 0.0)

        let promptSentToSummarizer = requestsAfter.first?.messages.last?.content ?? ""
        XCTAssertTrue(promptSentToSummarizer.contains("Detailed output for turn 0"))
        XCTAssertTrue(promptSentToSummarizer.contains("Detailed output for turn 1"))
        XCTAssertFalse(promptSentToSummarizer.contains("Detailed output for turn 2"))

        // Resulting canonical messages: [initial user, checkpoint summary, turn 2 assistant, turn 2 tool]
        XCTAssertEqual(summarized.canonicalMessages.count, 4)
        XCTAssertEqual(summarized.canonicalMessages[0].content, "Original user goal")
        XCTAssertTrue(LLMSummaryCompactor.isCheckpoint(summarized.canonicalMessages[1]))
        XCTAssertTrue(summarized.canonicalMessages[1].content?.contains("Finished steps 0 and 1") == true)
        XCTAssertEqual(summarized.canonicalMessages[2].content, "Step 2")
        XCTAssertEqual(summarized.canonicalMessages[3].content, "Detailed output for turn 2")
        XCTAssertEqual(summarized.spend.totalTokens, 25)

        // Second checkpoint folding: add 2 more turns (now 3 turns after checkpoint) + a trailing user prompt with tailTurns = 0.
        // Trailing user prompt must be preserved after the checkpoint rather than swallowed into the summary.
        var secondWave = summarized.canonicalMessages
        for i in 3..<5 {
            secondWave.append(ChatMessage(
                role: "assistant",
                content: "Step \(i)",
                tool_calls: [ToolCall(id: "call-\(i)", function: FunctionCall(name: "tool_\(i)", arguments: "{}"))]
            ))
            secondWave.append(ChatMessage(
                role: "tool",
                content: "Detailed output for turn \(i)",
                tool_call_id: "call-\(i)",
                name: "tool_\(i)"
            ))
        }
        secondWave.append(ChatMessage(role: "user", content: "Active follow-up prompt"))

        let refolded = try await LLMSummaryCompactor(
            accumulateTurns: 2,
            tailTurns: 0,
            customPrompt: "Custom prompt"
        ).prepareTurn(messages: secondWave, model: "agent-model", connection: connection, llm: summaryLLM)
        XCTAssertEqual(refolded.canonicalMessages.count, 3)
        XCTAssertEqual(refolded.canonicalMessages[0].content, "Original user goal")
        XCTAssertTrue(LLMSummaryCompactor.isCheckpoint(refolded.canonicalMessages[1]))
        XCTAssertEqual(refolded.canonicalMessages[2].content, "Active follow-up prompt")
        let secondReq = await summaryLLM.requests.last
        XCTAssertEqual(secondReq?.messages.first?.content, "Custom prompt")
        XCTAssertTrue(secondReq?.messages.last?.content?.contains("<PREVIOUS_SUMMARY>") == true)
        XCTAssertFalse(secondReq?.messages.last?.content?.contains("Active follow-up prompt") == true)

        // Empty summarizer output must preserve original messages rather than discarding history.
        let blankSummarizer = MockSummaryLLMClient(summaryText: "   \n  ")
        let preservedOnBlank = try await LLMSummaryCompactor(
            accumulateTurns: 2,
            tailTurns: 0
        ).prepareTurn(messages: messages, model: "agent-model", connection: connection, llm: blankSummarizer)
        XCTAssertEqual(preservedOnBlank.canonicalMessages, messages)
        XCTAssertEqual(preservedOnBlank.spend.totalTokens, 25)

        let emptySummary = try await LLMSummaryCompactor().prepareTurn(
            messages: [],
            model: "agent-model",
            connection: connection,
            llm: summaryLLM
        )
        XCTAssertTrue(emptySummary.canonicalMessages.isEmpty)
    }

    func testHybridCompactionMasksImmediatelyAndSummarizesUnmaskedHistoryAtThreshold() async throws {
        var messages: [ChatMessage] = [
            ChatMessage(role: "user", content: "Build feature X")
        ]
        // Add 2 turns first (below N=2, M=1 threshold of 3, but above W=1 masking window)
        for i in 0..<2 {
            messages.append(ChatMessage(
                role: "assistant",
                content: "Turn \(i)",
                tool_calls: [ToolCall(id: "c-\(i)", function: FunctionCall(name: "run", arguments: "{}"))]
            ))
            messages.append(ChatMessage(
                role: "tool",
                content: "Unmasked secret detail \(i)\nSecond line \(i)",
                tool_call_id: "c-\(i)",
                name: "run"
            ))
        }

        let summaryLLM = MockSummaryLLMClient(summaryText: "Summary of turns 0 and 1")
        let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")
        let hybrid = AgentCompactionStrategy.hybrid(
            maskWindow: 1,
            accumulateTurns: 2,
            tailTurns: 1
        )
        XCTAssertEqual(hybrid.compact(messages)[2].content, "Previous 2 lines omitted for brevity.")
        XCTAssertEqual(AgentCompactionStrategy.none.compact(messages), messages)
        XCTAssertEqual(AgentCompactionStrategy.llmSummary().compact(messages), messages)

        // Step A: At 2 turns (< N+M=3), LLM-Summary does not fire, but Observation Masking (W=1) masks turn 0 in requestMessages while keeping canonicalMessages unmasked.
        let stepA = try await hybrid.prepareTurn(
            messages: messages,
            model: "agent-model",
            connection: connection,
            llm: summaryLLM
        )
        let summaryCallsAfterA = await summaryLLM.requests.count
        XCTAssertEqual(summaryCallsAfterA, 0)
        // Turn 0 is masked in requestMessages
        XCTAssertEqual(stepA.requestMessages[2].content, "Previous 2 lines omitted for brevity.")
        // Turn 0 is still unmasked in canonicalMessages
        XCTAssertEqual(stepA.canonicalMessages[2].content, "Unmasked secret detail 0\nSecond line 0")

        // Step B: Append Turn 2 (now 3 turns >= N+M=3) and run hybrid.prepareTurn on canonicalMessages.
        // The summarizer must receive the UNMASKED content of turns 0 and 1!
        var messagesForStepB = stepA.canonicalMessages
        messagesForStepB.append(ChatMessage(
            role: "assistant",
            content: "Turn 2",
            tool_calls: [ToolCall(id: "c-2", function: FunctionCall(name: "run", arguments: "{}"))]
        ))
        messagesForStepB.append(ChatMessage(
            role: "tool",
            content: "Unmasked secret detail 2\nSecond line 2",
            tool_call_id: "c-2",
            name: "run"
        ))

        let stepB = try await hybrid.prepareTurn(
            messages: messagesForStepB,
            model: "agent-model",
            connection: connection,
            llm: summaryLLM
        )
        let summaryRequests = await summaryLLM.requests
        XCTAssertEqual(summaryRequests.count, 1)
        let summarizerInput = summaryRequests.first?.messages.last?.content ?? ""
        XCTAssertTrue(summarizerInput.contains("Unmasked secret detail 0"))
        XCTAssertTrue(summarizerInput.contains("Unmasked secret detail 1"))

        // Canonical messages are now folded: [user, checkpoint, turn 2 assistant, turn 2 tool]
        XCTAssertEqual(stepB.canonicalMessages.count, 4)
        XCTAssertTrue(LLMSummaryCompactor.isCheckpoint(stepB.canonicalMessages[1]))
        XCTAssertEqual(stepB.requestMessages[3].content, "Unmasked secret detail 2\nSecond line 2")
    }

    // MARK: - Attribution & Metadata

    func testAgentLoopAttributesTurnAndCompactionRequests() async throws {
        let llm = AttributionLLMClient()
        let agent = AgentIdentity(id: "agent-1", name: "Planner", parentID: "root")
        _ = try await AgentLoop.runConversationalTurn(
            history: [],
            userPrompt: "Go",
            model: "test-model",
            compaction: CallingCompactor(),
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: StaticAgentToolProvider(systemPrompt: "System.", tools: [EchoTool()]),
            agent: agent
        )

        let requests = await llm.requests
        XCTAssertEqual(requests.map { $0.metadata?.purpose }, [.compaction, .turn, .compaction, .turn])
        XCTAssertEqual(requests.map { $0.metadata?.round }, [1, 1, 2, 2])
        XCTAssertTrue(requests.allSatisfy { $0.metadata?.agent == agent })
        let turnIDs = Set(requests.compactMap { $0.metadata?.turnID })
        XCTAssertEqual(turnIDs.count, 1)

        // Without an agent the turn is still numbered, so clients can group its rounds.
        let anonymous = AttributionLLMClient()
        let second = try await AgentLoop.runConversationalTurn(
            history: [],
            userPrompt: "Again",
            model: "test-model",
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: anonymous,
            provider: StaticAgentToolProvider(systemPrompt: "System.", tools: [EchoTool()])
        )
        XCTAssertEqual(second.reply, "done")
        let anonymousRequests = await anonymous.requests
        XCTAssertTrue(anonymousRequests.allSatisfy { $0.metadata?.agent == nil && $0.metadata?.turnID != nil })
        XCTAssertFalse(turnIDs.contains(anonymousRequests.first?.metadata?.turnID ?? ""))
    }

    func testAgentLoopLeavesCompactorMetadataInPlace() async throws {
        let llm = AttributionLLMClient()
        let preset = AgentRequestMetadata(agent: AgentIdentity(id: "summarizer", name: "Summarizer"), purpose: .compaction)
        let client = AttributingLLMClient(base: llm, metadata: AgentRequestMetadata(purpose: .turn))
        var request = ChatCompletionRequest(model: "m", messages: [])
        request.metadata = preset
        _ = try await client.complete(request, connection: LLMSnapshot(baseURL: "", apiKey: ""))
        let recorded = await llm.requests
        XCTAssertEqual(recorded.first?.metadata, preset)
    }

    func testRequestMetadataIsNeverEncoded() throws {
        let request = ChatCompletionRequest(
            model: "m",
            messages: [ChatMessage(role: "user", content: "hi")],
            metadata: AgentRequestMetadata(agent: AgentIdentity(id: "a", name: "A"), turnID: "t", round: 1)
        )
        let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        XCTAssertFalse(json.contains("metadata"))
        XCTAssertFalse(json.contains("turnID"))
        let decoded = try JSONDecoder().decode(ChatCompletionRequest.self, from: Data(json.utf8))
        XCTAssertNil(decoded.metadata)
        XCTAssertEqual(decoded.model, "m")
    }

    // MARK: - Structured Context

    func testTemplateRendersNamedParametersAndRecordsWhereTheyLanded() {
        let template = PromptTemplate(key: "memories", version: "2", text: "Café notes:\n{memories}\nJSON: {\"a\": 1} {missing} {memories} {unclosed")
        let section = ContextSection(id: "master.memories", kind: .memory, template: template, parameters: [
            .list("memories", ["- one", "- twö"]),
            .text("unused", "kept for analytics")
        ])
        XCTAssertEqual(section.text, "Café notes:\n- one\n- twö\nJSON: {\"a\": 1} {missing} - one\n- twö {unclosed")
        XCTAssertEqual(section.placements.map(\.name), ["memories", "memories"])
        let utf8 = Array(section.text.utf8)
        for placement in section.placements {
            let value = String(decoding: utf8[placement.start..<(placement.start + placement.length)], as: UTF8.self)
            XCTAssertEqual(value, "- one\n- twö")
        }
        XCTAssertEqual(section.parameters.first?.items, 2)
        XCTAssertEqual(section.unreferencedParameters.map(\.name), ["unused"])
        XCTAssertEqual(template.placeholders, ["memories", "missing"])
    }

    func testContextRendersSectionsInOrderAndSkipsEmptyOnes() throws {
        var context = AgentContext([
            ContextSection(id: "role", kind: .instructions, stability: .fixed, text: "You are a planner."),
            ContextSection(id: "empty", kind: .state, text: "")
        ])
        XCTAssertFalse(context.isEmpty)
        XCTAssertTrue(AgentContext([ContextSection(id: "e", kind: .state, text: "")]).isEmpty)

        context = context.appending(ContextSection(
            id: "notes",
            kind: .memory,
            template: PromptTemplate(key: "notes", text: "## Notes\n{notes}"),
            parameters: [.text("notes", "ünïcode")]
        ))
        let (text, segments) = context.rendered(message: 0)
        XCTAssertEqual(text, context.render())
        XCTAssertEqual(text, "You are a planner.\n\n## Notes\nünïcode")
        XCTAssertEqual(segments.map(\.section.id), ["role", "notes"])
        XCTAssertEqual(segments.map(\.start), [0, "You are a planner.\n\n".utf8.count])
        let manifest = ContextManifest(segments: segments)
        XCTAssertEqual(manifest.validated(against: [ChatMessage(role: "system", content: text)]), manifest)
        XCTAssertEqual(manifest.validated(against: [ChatMessage(role: "system", content: "Rewritten. " + text)]).segments.count, 0)
        XCTAssertEqual(AgentContext(literal: "Plain.").render(), "Plain.")

        let encodedKind = try JSONEncoder().encode(ContextSection.Kind.persona)
        let decodedKind = try JSONDecoder().decode(ContextSection.Kind.self, from: encodedKind)
        XCTAssertEqual(decodedKind, ContextSection.Kind(rawValue: "persona"))
    }

    func testAgentLoopDescribesContextSectionsSkillsAndSummaries() async throws {
        let llm = AttributionLLMClient()
        let context = AgentContext([
            ContextSection(id: "role", kind: .instructions, stability: .fixed, text: "You plan."),
            ContextSection(id: "board", kind: .state, stability: .turn,
                           template: PromptTemplate(key: "board", version: "1", text: "Cards: {cards}"),
                           parameters: [.list("cards", ["a", "b"], separator: ", ")])
        ])
        let skill = AgentSkill(id: "plan", name: "Planning", description: "How to plan.", instructions: "Plan well.")
        let checkpoint = ChatMessage(role: "user", content: "\(LLMSummaryCompactor.checkpointHeader)\nEarlier work.")
        _ = try await AgentLoop.runConversationalTurn(
            history: [ChatMessage(role: "user", content: "Start"), checkpoint],
            userPrompt: "Go",
            model: "test-model",
            // The archive strategy would add its guidance for the summary; this test is about the sections alone.
            compaction: AgentCompactionStrategy.none,
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: StaticAgentToolProvider(context: context, tools: [EchoTool()], skills: [skill]),
            agent: AgentIdentity(id: "planner", name: "Planner")
        )

        let recorded = await llm.requests
        let first = try XCTUnwrap(recorded.first)
        let manifest = try XCTUnwrap(first.metadata?.context)
        XCTAssertEqual(manifest.segments.map(\.section.id), ["role", "board", "skills", "summary"])
        XCTAssertEqual(manifest.segments.map(\.message), [0, 0, 0, 2])
        XCTAssertEqual(manifest.validated(against: first.messages), manifest)
        XCTAssertEqual(first.messages.first?.content, StaticAgentToolProvider(context: context, tools: []).baseSystemPrompt
                       + "\n\n" + AgentSkill.systemPromptSection(for: [skill]))
        XCTAssertEqual(manifest.segments[1].section.template?.key, "board")
        XCTAssertEqual(manifest.segments[1].section.text, "Cards: a, b")

        let json = String(decoding: try JSONEncoder().encode(first), as: UTF8.self)
        XCTAssertFalse(json.contains("segments"))
    }

    // MARK: - On-demand compaction

    func testCompactNowFoldsBelowThresholdAndKeepsTrailingPrompt() async throws {
        let messages = [
            ChatMessage(role: "user", content: "Original goal"),
            ChatMessage(role: "assistant", content: "First answer"),
            ChatMessage(role: "user", content: "Follow-up"),
            ChatMessage(role: "assistant", content: "Second answer"),
            ChatMessage(role: "user", content: "Pending prompt")
        ]
        let llm = MockSummaryLLMClient(summaryText: "<COMPLETED>Answered twice</COMPLETED>")
        let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")

        // No tool-calling turns at all: prepareTurn would never fold this.
        let result = try await LLMSummaryCompactor().compactNow(
            messages: messages, model: "agent-model", connection: connection, llm: llm
        )

        XCTAssertEqual(result.canonicalMessages.map(\.content), [
            "Original goal",
            "\(LLMSummaryCompactor.checkpointHeader)\n<COMPLETED>Answered twice</COMPLETED>",
            "Pending prompt"
        ])
        let prompt = await llm.requests.first?.messages.last?.content ?? ""
        XCTAssertTrue(prompt.contains("Second answer"))
        XCTAssertFalse(prompt.contains("Pending prompt"))
        XCTAssertEqual(result.spend.totalTokens, 25)
    }

    func testCompactNowFoldsFromLastCheckpointAndSkipsWhenNothingNew() async throws {
        let checkpoint = ChatMessage(role: "user", content: "\(LLMSummaryCompactor.checkpointHeader)\nOld summary")
        let llm = MockSummaryLLMClient(summaryText: "New summary")
        let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")

        let folded = try await LLMSummaryCompactor().compactNow(
            messages: [ChatMessage(role: "user", content: "Goal"), checkpoint, ChatMessage(role: "assistant", content: "Since")],
            model: "agent-model", connection: connection, llm: llm
        )
        XCTAssertEqual(folded.canonicalMessages.map(\.content), [
            "Goal", "\(LLMSummaryCompactor.checkpointHeader)\nNew summary"
        ])
        let prompt = await llm.requests.first?.messages.last?.content ?? ""
        XCTAssertTrue(prompt.contains("<PREVIOUS_SUMMARY>"))

        let unchanged = try await LLMSummaryCompactor().compactNow(
            messages: [ChatMessage(role: "user", content: "Goal")],
            model: "agent-model", connection: connection, llm: llm
        )
        XCTAssertEqual(unchanged.canonicalMessages.map(\.content), ["Goal"])
        let requestCount = await llm.requests.count
        XCTAssertEqual(requestCount, 1)

        // Re-compacting when the conversation already ends with a checkpoint makes no new LLM call.
        let alreadyCompacted = try await LLMSummaryCompactor().compactNow(
            messages: folded.canonicalMessages,
            model: "agent-model", connection: connection, llm: llm
        )
        XCTAssertEqual(alreadyCompacted.canonicalMessages, folded.canonicalMessages)
        let afterRepeatedCompact = await llm.requests.count
        XCTAssertEqual(afterRepeatedCompact, 1)
    }

    func testCompactionCanFoldTheInitialUserMessage() async throws {
        let checkpoint = ChatMessage(role: "user", content: "\(LLMSummaryCompactor.checkpointHeader)\nOld summary")
        let messages = [
            ChatMessage(role: "user", content: "Original goal"),
            checkpoint,
            ChatMessage(role: "assistant", content: "Since"),
            ChatMessage(role: "user", content: "Pending prompt")
        ]
        let llm = MockSummaryLLMClient(summaryText: "New summary")
        let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")

        let result = try await LLMSummaryCompactor(preservesInitialUserMessage: false).compactNow(
            messages: messages, model: "agent-model", connection: connection, llm: llm
        )

        XCTAssertEqual(result.canonicalMessages.map(\.content), [
            "\(LLMSummaryCompactor.checkpointHeader)\nNew summary",
            "Pending prompt"
        ])
        let prompt = await llm.requests.first?.messages.last?.content ?? ""
        XCTAssertFalse(prompt.contains("INITIAL USER GOAL"))
        XCTAssertTrue(prompt.contains("Original goal"))
        XCTAssertTrue(prompt.contains("<PREVIOUS_SUMMARY>"))
        XCTAssertFalse(prompt.contains("Pending prompt"))

        // Re-compacting when only a checkpoint and a trailing user prompt remain skips the LLM call.
        let repeated = try await LLMSummaryCompactor(preservesInitialUserMessage: false).compactNow(
            messages: result.canonicalMessages, model: "agent-model", connection: connection, llm: llm
        )
        XCTAssertEqual(repeated.canonicalMessages, result.canonicalMessages)
        let requestCount = await llm.requests.count
        XCTAssertEqual(requestCount, 1)
    }

    func testLLMSummaryConfigDecodesOlderEncodingsAsPreservingTheInitialUserMessage() throws {
        let legacy = #"{"accumulateTurns":5,"tailTurns":2}"#
        let decoded = try JSONDecoder().decode(LLMSummaryConfig.self, from: Data(legacy.utf8))
        XCTAssertTrue(decoded.preservesInitialUserMessage)
        XCTAssertEqual(decoded.accumulateTurns, 5)

        let folding = LLMSummaryConfig(preservesInitialUserMessage: false)
        let roundTripped = try JSONDecoder().decode(LLMSummaryConfig.self, from: JSONEncoder().encode(folding))
        XCTAssertEqual(roundTripped, folding)
    }

    func testAgentLoopCompactUsesStrategySummarizerAndAttributesRequest() async throws {
        let history = [
            ChatMessage(role: "user", content: "Goal"),
            ChatMessage(role: "assistant", content: "Read it", tool_calls: [
                ToolCall(id: "c1", function: FunctionCall(name: "read", arguments: "{}"))
            ]),
            ChatMessage(role: "tool", content: String(repeating: "x", count: 500), tool_call_id: "c1", name: "read"),
            ChatMessage(role: "assistant", content: "Done")
        ]
        let llm = MockSummaryLLMClient(summaryText: "Summary")
        let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")
        let agent = AgentIdentity(id: "chat", name: "Chat")

        // Observation masking has no summarizer of its own, so the default one folds.
        let result = try await AgentLoop.compact(
            history: history,
            model: "agent-model",
            compaction: AgentCompactionStrategy.observationMasking(window: 0),
            connection: connection,
            llm: llm,
            agent: agent
        )

        XCTAssertEqual(result.canonicalMessages.count, 2)
        XCTAssertTrue(LLMSummaryCompactor.isCheckpoint(result.canonicalMessages[1]))
        let requests = await llm.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.metadata?.purpose, .compaction)
        XCTAssertEqual(request.metadata?.agent, agent)
        XCTAssertNotNil(request.metadata?.turnID)
    }

    // MARK: - Conversation Context

    func testHistoryBridgeDerivesStableIDsAndDropsSystemMessages() throws {
        let history = [
            ChatMessage(role: "system", content: "Old prompt"),
            ChatMessage(role: "user", content: "Hi"),
            ChatMessage(role: "assistant", content: "Hello"),
            ChatMessage(role: "user", content: "Hi")
        ]
        let first = AgentContext(id: "conv", history: history)
        let second = AgentContext(id: "conv", history: history)

        XCTAssertEqual(first.entries.map(\.id), second.entries.map(\.id))
        XCTAssertEqual(Set(first.entries.map(\.id)).count, 3)
        XCTAssertEqual(first.entries.map(\.kind), [.user, .assistant, .user])
        XCTAssertEqual(first.history, Array(history.dropFirst()))
        XCTAssertEqual(first.window(), Array(history.dropFirst()))

        let decoded = try JSONDecoder().decode(AgentContext.self, from: JSONEncoder().encode(first))
        XCTAssertEqual(decoded, first)

        // Contexts encoded before they held a conversation still decode.
        let older = #"{"sections":[{"id":"role","kind":"instructions","parameters":[],"text":"Plan.","placements":[]}],"separator":"\n\n"}"#
        let legacy = try JSONDecoder().decode(AgentContext.self, from: Data(older.utf8))
        XCTAssertNil(legacy.id)
        XCTAssertTrue(legacy.entries.isEmpty)
        XCTAssertEqual(legacy.render(), "Plan.")
    }

    func testApplyCompactionMarksFoldedEntriesAndPlacesTheSummaryWhereTheyWere() throws {
        var context = AgentContext(id: "conv", entries: [])
        let messages = (0..<5).map { ChatMessage(role: $0.isMultiple(of: 2) ? "user" : "assistant", content: "m\($0)") }
        for message in messages {
            context.append(message, turnID: "t1", round: 1)
        }
        let ids = context.entries.map(\.id)
        let checkpoint = ChatMessage(role: "user", content: "\(LLMSummaryCompactor.checkpointHeader)\nm1 to m3")

        context.applyCompaction([messages[0], checkpoint, messages[4]], turnID: "t2", round: 3)

        XCTAssertEqual(context.history, [messages[0], checkpoint, messages[4]])
        XCTAssertEqual(context.entries.count, 6)
        let summary = context.entries[4]
        XCTAssertEqual(summary.kind, .summary)
        XCTAssertEqual(summary.turnID, "t2")
        XCTAssertEqual(summary.round, 3)
        XCTAssertEqual(context.entries.map(\.id), Array(ids[0...3]) + [summary.id, ids[4]])
        XCTAssertEqual(context.entries[1...3].map(\.state), Array(repeating: .summarized(by: summary.id), count: 3))
        XCTAssertTrue(context.entries[0].isActive)

        // Compacting again folds the earlier summary into the next one, and the same history changes nothing.
        let unchanged = context
        context.applyCompaction(context.history)
        XCTAssertEqual(context, unchanged)
        let next = ChatMessage(role: "user", content: "\(LLMSummaryCompactor.checkpointHeader)\nm0 to m4")
        context.applyCompaction([next])
        XCTAssertEqual(context.entries.count, 7)
        XCTAssertEqual(context.entries.filter(\.isActive).map(\.message), [next])
        XCTAssertEqual(context.entries[4].state, .summarized(by: context.entries[6].id))

        // A compactor that only drops messages leaves them summarized by nothing.
        var dropped = AgentContext(history: messages)
        dropped.applyCompaction(Array(messages.suffix(2)))
        XCTAssertEqual(dropped.entries.prefix(3).map(\.state), Array(repeating: .summarized(by: nil), count: 3))
        XCTAssertEqual(dropped.entries.count, 5)
    }

    func testAgentLoopRecordsTurnEntriesAndSendsTheConversationWindow() async throws {
        let llm = AttributionLLMClient()
        let earlier = [ChatMessage(role: "user", content: "Earlier"), ChatMessage(role: "assistant", content: "Noted")]
        let provider = StaticAgentToolProvider(
            context: AgentContext([ContextSection(id: "role", kind: .instructions, text: "You plan.")]),
            tools: [EchoTool()]
        )
        let result = try await AgentLoop.runConversationalTurn(
            context: AgentContext(id: "conv-1", history: earlier),
            userPrompt: "Go",
            model: "test-model",
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: provider
        )

        let entries = result.context.entries
        XCTAssertEqual(result.context.id, "conv-1")
        XCTAssertEqual(result.context.sections.map(\.id), ["role"])
        XCTAssertEqual(entries.map(\.kind), [.user, .assistant, .user, .assistant, .toolResult, .assistant])
        XCTAssertEqual(result.messages, result.context.history)
        let added = Array(entries.dropFirst(2))
        XCTAssertEqual(added.map(\.round), [1, 1, 1, 2])
        XCTAssertEqual(Set(added.compactMap(\.turnID)).count, 1)
        XCTAssertTrue(entries.prefix(2).allSatisfy { $0.turnID == nil })

        let requests = await llm.requests
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            let metadata = try XCTUnwrap(request.metadata)
            let conversation = try XCTUnwrap(metadata.conversation)
            let window = try XCTUnwrap(metadata.window)
            XCTAssertEqual(conversation.id, "conv-1")
            XCTAssertEqual(metadata.turnID, added.first?.turnID)
            XCTAssertEqual(window.slots.map(\.message), Array(1..<request.messages.count))
            XCTAssertEqual(window.slots.map(\.entryID), conversation.entries.filter(\.isActive).map(\.id))
            XCTAssertTrue(window.slots.allSatisfy { !$0.isMasked })
        }
        // The second round's conversation already holds the first round's call and result.
        XCTAssertEqual(requests[1].metadata?.conversation?.entries.map(\.id), entries.dropLast().map(\.id))
    }

    func testAgentLoopMarksMaskedEntriesWhileKeepingTheirContent() async throws {
        let output = String(repeating: "line\n", count: 40)
        let history = [
            ChatMessage(role: "user", content: "Read it"),
            ChatMessage(role: "assistant", tool_calls: [ToolCall(id: "c0", function: FunctionCall(name: "read", arguments: "{}"))]),
            ChatMessage(role: "tool", content: output, tool_call_id: "c0", name: "read"),
            ChatMessage(role: "assistant", content: "Read.")
        ]
        let llm = ScriptedLLMClient([
            ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "Done."))])
        ])
        let result = try await AgentLoop.runConversationalTurn(
            context: AgentContext(history: history),
            userPrompt: "Next",
            model: "test-model",
            compaction: ObservationMaskingCompactor(window: 0),
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: StaticAgentToolProvider(systemPrompt: "System.", tools: [])
        )

        let requests = await llm.requests
        let request = try XCTUnwrap(requests.first)
        let window = try XCTUnwrap(request.metadata?.window)
        XCTAssertEqual(window.slots.map(\.isMasked), [false, false, true, false, false])
        XCTAssertNotEqual(request.messages[3].content, output)
        XCTAssertEqual(result.context.entries[2].message.content, output)
    }

    func testAgentLoopDescribesHostUpdatesInTheManifest() async throws {
        let llm = ScriptedLLMClient([
            ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "Seen."))])
        ])
        let update = ContextSection(id: "board.update", kind: .update, title: "Board changed", text: "Card 7 moved.")
        var context = AgentContext(id: "conv", entries: [])
        context.append(ChatMessage(role: "user", content: update.text), section: update)

        _ = try await AgentLoop.runConversationalTurn(
            context: context,
            userPrompt: "What changed?",
            model: "test-model",
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: StaticAgentToolProvider(systemPrompt: "System.", tools: [])
        )

        XCTAssertEqual(context.entries.first?.kind, .update)
        let requests = await llm.requests
        let request = try XCTUnwrap(requests.first)
        let manifest = try XCTUnwrap(request.metadata?.context)
        XCTAssertEqual(manifest.segments.map(\.section.id), ["system", "board.update"])
        XCTAssertEqual(manifest.segments.last?.message, 1)
        XCTAssertEqual(manifest.validated(against: request.messages), manifest)
    }

    func testCompactContextKeepsFoldedEntriesAndNamesTheSummaryRequest() async throws {
        let history = [
            ChatMessage(role: "user", content: "Goal"),
            ChatMessage(role: "assistant", content: "First"),
            ChatMessage(role: "user", content: "More"),
            ChatMessage(role: "assistant", content: "Second")
        ]
        let llm = MockSummaryLLMClient(summaryText: "Summary")
        let original = AgentContext(id: "conv", history: history)

        let result = try await AgentLoop.compact(
            context: original,
            model: "agent-model",
            compaction: AgentCompactionStrategy.llmSummary(),
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm
        )

        XCTAssertTrue(result.didCompact)
        XCTAssertEqual(result.context.entries.count, history.count + 1)
        XCTAssertEqual(result.context.entries.filter { !$0.isActive }.map(\.id), Array(original.entries.dropFirst().map(\.id)))
        let summary = try XCTUnwrap(result.context.entries.first { $0.kind == .summary })
        let requests = await llm.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(summary.turnID, request.metadata?.turnID)
        XCTAssertEqual(result.context.history.count, 2)
    }

    // MARK: - Content parts

    func testTextMessagesEncodeContentAsAString() throws {
        let data = try JSONEncoder().encode(ChatMessage(role: "user", content: "Hi"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["content"] as? String, "Hi")

        let empty = try JSONEncoder().encode(ChatMessage(role: "assistant", tool_calls: []))
        let emptyObject = try XCTUnwrap(JSONSerialization.jsonObject(with: empty) as? [String: Any])
        XCTAssertNil(emptyObject["content"])
        XCTAssertEqual(try JSONDecoder().decode(ChatMessage.self, from: empty).parts, nil)
    }

    func testContentPartsEncodeAsOpenAIPartsAndRoundTrip() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let message = ChatMessage(role: "user", parts: [
            .text("Look"),
            .image(.data(png, mimeType: "image/png")),
            .image(.url(URL(string: "https://example.com/cat.jpg")!)),
            .file(.data(Data("a,b".utf8), mimeType: "text/csv", name: "rows.csv")),
            .file(.url(URL(string: "https://example.com/report.pdf")!, mimeType: "application/pdf", name: "report.pdf")),
            .image(.reference("asset-1", mimeType: "image/jpeg", name: "photo.jpg"))
        ])

        let data = try JSONEncoder().encode(message)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let parts = try XCTUnwrap(object["content"] as? [[String: Any]])
        XCTAssertEqual(parts.map { $0["type"] as? String }, ["text", "image_url", "image_url", "file", "file", "x_reference"])
        XCTAssertEqual((parts[1]["image_url"] as? [String: Any])?["url"] as? String,
                       "data:image/png;base64," + png.base64EncodedString())
        XCTAssertEqual((parts[3]["file"] as? [String: Any])?["filename"] as? String, "rows.csv")

        XCTAssertEqual(try JSONDecoder().decode(ChatMessage.self, from: data), message)
    }

    func testContentReadsAndReplacesTextWhileKeepingAttachments() {
        let image = ChatAttachment.url(URL(string: "https://example.com/a.png")!)
        var message = ChatMessage(role: "user", parts: [.text("One"), .image(image), .text("Two")])
        XCTAssertEqual(message.content, "One\nTwo")
        XCTAssertEqual(message.attachments, [image])

        message.content = "Replaced"
        XCTAssertEqual(message.parts, [.text("Replaced"), .image(image)])
        message.content = nil
        XCTAssertEqual(message.parts, [.image(image)])
        XCTAssertEqual(ChatMessage(role: "user", content: "x").parts, [.text("x")])
    }

    func testResolvingReferencesReplacesOnlyReferences() async throws {
        let message = ChatMessage(role: "user", parts: [
            .text("See"),
            .image(.reference("r1", mimeType: "image/png")),
            .file(.url(URL(string: "https://example.com/f.txt")!))
        ])
        let resolved = await message.resolvingReferences { attachment in
            ChatAttachment.data(Data([1, 2]), mimeType: attachment.mimeType ?? "")
        }
        XCTAssertEqual(resolved.parts?[1], .image(.data(Data([1, 2]), mimeType: "image/png")))
        XCTAssertEqual(resolved.parts?[2], message.parts?[2])
    }

    func testDigestIsUnchangedForTextAndCoversAttachments() {
        let text = ChatMessage(role: "user", content: "Hello")
        // The value text-only messages had before attachments existed, so saved ids keep matching.
        XCTAssertEqual(AgentContext(history: [text]).entries.first?.id, "m-d3f9493d232294a0-0")

        let withImage = ChatMessage(role: "user", parts: [.text("Hello"), .image(.data(Data([1]), mimeType: "image/png"))])
        let otherImage = ChatMessage(role: "user", parts: [.text("Hello"), .image(.data(Data([2]), mimeType: "image/png"))])
        XCTAssertNotEqual(AgentContext.digest(of: withImage), AgentContext.digest(of: text))
        XCTAssertNotEqual(AgentContext.digest(of: withImage), AgentContext.digest(of: otherImage))
    }

    func testMaskingDropsAttachmentsAndTheSummaryNamesThem() {
        let output = String(repeating: "line\n", count: 40)
        let messages = [
            ChatMessage(role: "user", content: "Look"),
            ChatMessage(role: "assistant", tool_calls: [ToolCall(id: "c0", function: FunctionCall(name: "shot", arguments: "{}"))]),
            ChatMessage(role: "tool", parts: [.text(output), .image(.data(Data([1]), mimeType: "image/png"))],
                        tool_call_id: "c0", name: "shot"),
            ChatMessage(role: "assistant", tool_calls: [ToolCall(id: "c1", function: FunctionCall(name: "shot", arguments: "{}"))]),
            ChatMessage(role: "tool", content: "ok", tool_call_id: "c1", name: "shot")
        ]
        let masked = ObservationMaskingCompactor(window: 1).compact(messages)
        XCTAssertEqual(masked[2].attachments, [])
        XCTAssertNotEqual(masked[2].content, output)

        let transcript = LLMSummaryCompactor.renderTranscript(initialUserContext: "", slice: [
            ChatMessage(role: "user", parts: [.text("Here"), .file(.data(Data([1]), mimeType: "text/csv", name: "rows.csv"))])
        ])
        XCTAssertTrue(transcript.contains("[file: rows.csv, text/csv]"))
    }

    // MARK: - Requests read back from the context

    func testRequestMessagesCanBeReadBackFromTheContextAndWindow() async throws {
        let output = String(repeating: "line\n", count: 40)
        let history = [
            ChatMessage(role: "user", content: "Read it"),
            ChatMessage(role: "assistant", tool_calls: [ToolCall(id: "c0", function: FunctionCall(name: "echo", arguments: "{}"))]),
            ChatMessage(role: "tool", content: output, tool_call_id: "c0", name: "echo"),
            ChatMessage(role: "assistant", content: "Read.")
        ]
        let compactors: [any AgentContextCompactor] = [
            AgentCompactionStrategy.none,
            ObservationMaskingCompactor(window: 0),
            DroppingCompactor(),
            RewritingCompactor()
        ]
        for compactor in compactors {
            let llm = AttributionLLMClient()
            _ = try await AgentLoop.runConversationalTurn(
                context: AgentContext(id: "conv", history: history),
                userPrompt: "Next",
                model: "test-model",
                compaction: compactor,
                connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
                llm: llm,
                provider: StaticAgentToolProvider(systemPrompt: "System.", tools: [EchoTool()])
            )
            for request in await llm.requests where request.metadata?.purpose == .turn {
                let metadata = try XCTUnwrap(request.metadata)
                let conversation = try XCTUnwrap(metadata.conversation)
                let window = try XCTUnwrap(metadata.window, "\(compactor)")
                XCTAssertEqual(conversation.messages(in: window), request.messages, "\(compactor)")
            }
        }
    }

    func testWindowRecordsWhatWasSentInPlaceOfRewrittenEntries() async throws {
        let llm = AttributionLLMClient()
        _ = try await AgentLoop.runConversationalTurn(
            context: AgentContext(history: [ChatMessage(role: "user", content: "Earlier")]),
            userPrompt: "Next",
            model: "test-model",
            compaction: RewritingCompactor(),
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: StaticAgentToolProvider(systemPrompt: "System.", tools: [EchoTool()])
        )
        let requests = await llm.requests
        let request = try XCTUnwrap(requests.first)
        let window = try XCTUnwrap(request.metadata?.window)
        XCTAssertEqual(window.slots.map(\.isMasked), [true, true])
        XCTAssertEqual(window.slots.first?.projection?.content, "[rewritten] Earlier")
        XCTAssertEqual(request.metadata?.conversation?.entries.first?.message.content, "Earlier")
    }

    func testProjectedRejectsWindowsThatDoNotFitTheContext() {
        let context = AgentContext(history: [
            ChatMessage(role: "user", content: "Go"),
            ChatMessage(role: "assistant", tool_calls: [ToolCall(id: "c0", function: FunctionCall(name: "echo", arguments: "{}"))]),
            ChatMessage(role: "tool", content: "out", tool_call_id: "c0")
        ])
        let ids = context.entries.map(\.id)
        XCTAssertEqual(context.projected(nil)?.count, 3)
        XCTAssertEqual(context.messages(in: ContextWindow(slots: [ContextWindow.Slot(message: 0, entryID: ids[0])])),
                       [context.entries[0].message])
        XCTAssertNil(context.projected(ContextWindow(slots: [ContextWindow.Slot(message: 0, entryID: "missing")])))
        XCTAssertNil(context.projected(ContextWindow(slots: [
            ContextWindow.Slot(message: 0, entryID: ids[0]), ContextWindow.Slot(message: 1, entryID: ids[0])
        ])))
        XCTAssertNil(context.projected(ContextWindow(slots: [
            ContextWindow.Slot(message: 0, entryID: ids[2], projection: ChatMessage(role: "tool", content: "x", tool_call_id: "other"))
        ])))
        XCTAssertNil(context.projected(ContextWindow(slots: [
            ContextWindow.Slot(message: 0, entryID: ids[0], projection: ChatMessage(role: "assistant", content: "Go"))
        ])))
    }

    func testUserContentIsRecordedWithItsAttachments() async throws {
        let llm = ScriptedLLMClient([
            ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "A cat."))])
        ])
        let image = ChatAttachment.data(Data([1, 2, 3]), mimeType: "image/png")
        let result = try await AgentLoop.runConversationalTurn(
            context: AgentContext(id: "conv", entries: []),
            userContent: [.text("What is this?"), .image(image)],
            model: "test-model",
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: StaticAgentToolProvider(systemPrompt: "System.", tools: [])
        )
        XCTAssertEqual(result.context.entries.first?.message.attachments, [image])
        let requests = await llm.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.messages.last?.attachments, [image])
    }

    func testAStoppedTurnsUnansweredCallsAreAnsweredBeforeTheNextTurn() async throws {
        var calls = ChatMessage(role: "assistant")
        calls.tool_calls = [ToolCall(id: "c1", function: FunctionCall(name: "echo", arguments: "{}")),
                            ToolCall(id: "c2", function: FunctionCall(name: "echo", arguments: "{}"))]
        let history = [ChatMessage(role: "user", content: "Go"), calls,
                       ChatMessage(role: "tool", content: "done", tool_call_id: "c1", name: "echo")]
        let llm = ScriptedLLMClient([
            ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "Ok."))])
        ])
        let result = try await AgentLoop.runConversationalTurn(
            context: AgentContext(history: history), userPrompt: "Next", model: "test-model",
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"), llm: llm,
            provider: StaticAgentToolProvider(systemPrompt: "System.", tools: [])
        )
        let requests = await llm.requests
        let sent = try XCTUnwrap(requests.first).messages
        XCTAssertEqual(sent.map(\.role), ["system", "user", "assistant", "tool", "tool", "user"])
        XCTAssertEqual(sent[4].tool_call_id, "c2")
        XCTAssertEqual(sent[4].content, AgentContext.unansweredToolResult)
        XCTAssertEqual(result.context.entries.count, 6)

        // A call the conversation moved past without answering is left as it is.
        var movedOn = AgentContext(history: [ChatMessage(role: "user", content: "Go"), calls, ChatMessage(role: "user", content: "Never mind")])
        movedOn.answerPendingToolCalls()
        XCTAssertEqual(movedOn.entries.count, 3)
    }

    func testPrepareRequestMatchesATurnsFirstRound() async throws {
        let llm = AttributionLLMClient()
        let context = AgentContext(id: "conv", history: [
            ChatMessage(role: "user", content: "Earlier"), ChatMessage(role: "assistant", content: "Noted")
        ])
        let provider = StaticAgentToolProvider(
            context: AgentContext([ContextSection(id: "role", kind: .instructions, stability: .fixed, text: "You plan.")]),
            tools: [EchoTool()]
        )
        let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")
        let prepared = await AgentLoop.prepareRequest(
            context: context, userContent: [.text("Go")], model: "test-model", connection: connection, provider: provider
        )
        _ = try await AgentLoop.runConversationalTurn(
            context: context, userPrompt: "Go", model: "test-model", connection: connection, llm: llm, provider: provider
        )
        let requests = await llm.requests
        let first = try XCTUnwrap(requests.first)
        XCTAssertEqual(prepared.messages, first.messages)
        XCTAssertEqual(prepared.tools, first.tools)
        XCTAssertEqual(prepared.metadata?.conversation?.sections, first.metadata?.conversation?.sections)
        XCTAssertEqual(prepared.metadata?.window?.slots.count, first.metadata?.window?.slots.count)
    }

    // MARK: - Token-threshold & in-conversation compaction

    func testLLMSummaryConfigDecodesNewThresholdAndInConversationFields() throws {
        let legacy = #"{"accumulateTurns":12,"tailTurns":4}"#
        let decoded = try JSONDecoder().decode(LLMSummaryConfig.self, from: Data(legacy.utf8))
        XCTAssertNil(decoded.tokenThreshold)
        XCTAssertEqual(decoded.minTurnsBetweenSummaries, 1)
        XCTAssertFalse(decoded.inConversationSummary)

        let full = LLMSummaryConfig(
            accumulateTurns: 60,
            tailTurns: 4,
            tokenThreshold: 50_000,
            minTurnsBetweenSummaries: 4,
            inConversationSummary: true
        )
        let roundTripped = try JSONDecoder().decode(LLMSummaryConfig.self, from: JSONEncoder().encode(full))
        XCTAssertEqual(roundTripped, full)
    }

    func testLLMSummaryTriggersOnTokenThresholdWithHysteresis() async throws {
        var messages: [ChatMessage] = [ChatMessage(role: "user", content: "Goal")]
        for i in 0..<4 {
            messages.append(ChatMessage(
                role: "assistant",
                content: "Step \(i)",
                tool_calls: [ToolCall(id: "c-\(i)", function: FunctionCall(name: "read", arguments: "{}"))]
            ))
            messages.append(ChatMessage(role: "tool", content: "Output \(i)", tool_call_id: "c-\(i)", name: "read"))
        }

        let compactor = LLMSummaryCompactor(
            accumulateTurns: 30,
            tailTurns: 2,
            tokenThreshold: 50_000,
            minTurnsBetweenSummaries: 3
        )
        let llm = MockSummaryLLMClient(summaryText: "Compact summary")
        let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")

        // Below tokenThreshold: does not compact.
        let below = try await compactor.prepareTurn(
            messages: messages,
            model: "agent-model",
            connection: connection,
            llm: llm,
            turnContext: AgentCompactionContext(lastPromptTokens: 40_000)
        )
        XCTAssertEqual(below.canonicalMessages, messages)
        let callsAfterBelow = await llm.requests.count
        XCTAssertEqual(callsAfterBelow, 0)

        // Above tokenThreshold, but only 4 tool turns (< tailTurns 2 + minTurnsBetweenSummaries 3 = 5): hysteresis holds.
        let held = try await compactor.prepareTurn(
            messages: messages,
            model: "agent-model",
            connection: connection,
            llm: llm,
            turnContext: AgentCompactionContext(lastPromptTokens: 60_000)
        )
        XCTAssertEqual(held.canonicalMessages, messages)
        let callsAfterHeld = await llm.requests.count
        XCTAssertEqual(callsAfterHeld, 0)

        // Add 5th tool turn (now 5 >= 2 + 3): tokenThreshold triggers!
        messages.append(ChatMessage(
            role: "assistant",
            content: "Step 4",
            tool_calls: [ToolCall(id: "c-4", function: FunctionCall(name: "read", arguments: "{}"))]
        ))
        messages.append(ChatMessage(role: "tool", content: "Output 4", tool_call_id: "c-4", name: "read"))

        let triggered = try await compactor.prepareTurn(
            messages: messages,
            model: "agent-model",
            connection: connection,
            llm: llm,
            turnContext: AgentCompactionContext(lastPromptTokens: 60_000)
        )
        let callsAfterTrigger = await llm.requests.count
        XCTAssertEqual(callsAfterTrigger, 1)
        XCTAssertTrue(triggered.canonicalMessages.contains(where: LLMSummaryCompactor.isCheckpoint))
        // Keeps the trailing 2 tool turns (4 messages) after the checkpoint + initial user goal.
        XCTAssertEqual(triggered.canonicalMessages.count, 6)
    }

    func testInConversationSummaryReusesPrefixAndToolsForSameModelAndFallsBackForOverrideModel() async throws {
        var messages: [ChatMessage] = [ChatMessage(role: "user", content: "Goal")]
        for i in 0..<3 {
            messages.append(ChatMessage(
                role: "assistant",
                content: "Step \(i)",
                tool_calls: [ToolCall(id: "c-\(i)", function: FunctionCall(name: "read", arguments: "{}"))]
            ))
            messages.append(ChatMessage(role: "tool", content: "Output \(i)", tool_call_id: "c-\(i)", name: "read"))
        }
        let tool = AgentToolDefinition(name: "read", description: "Read", parameters: .object(["type": .string("object")])).chatTool
        let turnContext = AgentCompactionContext(lastPromptTokens: 80_000, systemPrompt: "You are the Manager.", tools: [tool])
        let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")

        // Same model: preserves system prompt, native conversation prefix, and tools for prompt-cache reuse.
        let sameModelLLM = MockSummaryLLMClient(summaryText: "In-conv summary")
        let inConv = LLMSummaryCompactor(
            accumulateTurns: 2,
            tailTurns: 1,
            preservesInitialUserMessage: false,
            inConversationSummary: true
        )
        let res = try await inConv.prepareTurn(
            messages: messages,
            model: "claude-sonnet",
            connection: connection,
            llm: sameModelLLM,
            turnContext: turnContext
        )
        XCTAssertTrue(LLMSummaryCompactor.isCheckpoint(res.canonicalMessages[0]))
        let sameRequests = await sameModelLLM.requests
        let sameReq = try XCTUnwrap(sameRequests.first)
        XCTAssertEqual(sameReq.model, "claude-sonnet")
        XCTAssertEqual(sameReq.tools, [tool])
        XCTAssertEqual(sameReq.messages.first, ChatMessage(role: "system", content: "You are the Manager."))
        // Prefix of 2 folded tool turns (user + 2*(assistant+tool) = 5 messages) followed by final summary user directive.
        XCTAssertEqual(Array(sameReq.messages[1...5]), Array(messages[0..<5]))
        XCTAssertEqual(sameReq.messages.last?.role, "user")

        // Different summarizer model: falls back to standalone 2-message format with tools == nil.
        let cheapModelLLM = MockSummaryLLMClient(summaryText: "Standalone summary")
        let withCheap = LLMSummaryCompactor(
            accumulateTurns: 2,
            tailTurns: 1,
            summarizerModel: "claude-haiku",
            preservesInitialUserMessage: false,
            inConversationSummary: true
        )
        _ = try await withCheap.prepareTurn(
            messages: messages,
            model: "claude-sonnet",
            connection: connection,
            llm: cheapModelLLM,
            turnContext: turnContext
        )
        let cheapRequests = await cheapModelLLM.requests
        let cheapReq = try XCTUnwrap(cheapRequests.first)
        XCTAssertEqual(cheapReq.model, "claude-haiku")
        XCTAssertNil(cheapReq.tools)
        XCTAssertEqual(cheapReq.messages.count, 2)
        XCTAssertEqual(cheapReq.messages[0].role, "system")
    }

    // MARK: - Between-turns in-conversation compaction

    func testCompactBetweenTurnsExtendsTheLastTurnsRequest() async throws {
        let prompt = AgentContext([
            ContextSection(id: "role", kind: .instructions, stability: .fixed, text: "You plan."),
            ContextSection(id: "board", kind: .state, stability: .turn, text: "Cards: a")
        ])
        let provider = StaticAgentToolProvider(context: prompt, tools: [EchoTool()])
        let llm = PurposeLLMClient()
        let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")
        let agent = AgentIdentity(id: "planner", name: "Planner")
        let compaction = LLMSummaryCompactor(
            customPrompt: "Summarise for the planner.",
            inConversationSummary: true
        )
        let turn = try await AgentLoop.runConversationalTurn(
            context: AgentContext(id: "conv", history: []),
            userPrompt: "Plan it",
            model: "agent-model",
            compaction: compaction,
            connection: connection,
            llm: llm,
            provider: provider,
            agent: agent
        )

        let result = try await AgentLoop.compact(
            context: turn.context,
            model: "agent-model",
            compaction: compaction,
            connection: connection,
            llm: llm,
            provider: provider,
            agent: agent
        )

        XCTAssertTrue(result.didCompact)
        let turnRequests = await llm.turnRequests
        let summaryRequests = await llm.summaryRequests
        let last = try XCTUnwrap(turnRequests.last)
        let summary = try XCTUnwrap(summaryRequests.first)
        XCTAssertEqual(summaryRequests.count, 1)
        // The last round's request, its reply, then the directive.
        XCTAssertEqual(Array(summary.messages.prefix(last.messages.count)), last.messages)
        XCTAssertEqual(summary.messages.count, last.messages.count + 2)
        XCTAssertEqual(summary.messages[last.messages.count], ChatMessage(role: "assistant", content: "done"))
        XCTAssertEqual(summary.messages.last?.role, "user")
        XCTAssertTrue(summary.messages.last?.content?.hasPrefix("Summarise for the planner.") ?? false)
        XCTAssertEqual(summary.tools, last.tools)
        // Described as the turn's conversation, so a client cuts the prompt into the same sections.
        let conversation = try XCTUnwrap(summary.metadata?.conversation)
        XCTAssertEqual(conversation.sections, last.metadata?.conversation?.sections)
        XCTAssertEqual(conversation.id, "conv")
        XCTAssertEqual(conversation.messages(in: summary.metadata?.window), summary.messages)
        XCTAssertEqual(summary.metadata?.purpose, .compaction)
        XCTAssertEqual(summary.metadata?.agent, agent)
        XCTAssertNotNil(summary.metadata?.turnID)
    }

    func testCompactBetweenTurnsWithoutAProviderSendsAStandaloneTranscript() async throws {
        let history = [
            ChatMessage(role: "user", content: "Goal"),
            ChatMessage(role: "assistant", content: "Done")
        ]
        let llm = MockSummaryLLMClient(summaryText: "Summary")
        _ = try await AgentLoop.compact(
            context: AgentContext(id: "conv", history: history),
            model: "agent-model",
            compaction: LLMSummaryCompactor(inConversationSummary: true),
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm
        )
        let requests = await llm.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertNil(request.tools)
        XCTAssertEqual(request.messages.count, 2)
        XCTAssertNil(request.metadata?.conversation)
    }

    func testHybridInConversationSummarySendsThePrefixMaskedAsTheTurnSentIt() async throws {
        var messages: [ChatMessage] = [ChatMessage(role: "user", content: "Goal")]
        for i in 0..<3 {
            messages.append(ChatMessage(
                role: "assistant",
                content: "Step \(i)",
                tool_calls: [ToolCall(id: "c-\(i)", function: FunctionCall(name: "read", arguments: "{}"))]
            ))
            messages.append(ChatMessage(
                role: "tool",
                content: String(repeating: "output \(i) ", count: 20),
                tool_call_id: "c-\(i)",
                name: "read"
            ))
        }
        messages.append(ChatMessage(role: "assistant", content: "Finished"))
        let tool = AgentToolDefinition(name: "read", description: "Read", parameters: .object(["type": .string("object")]))
            .chatTool
        let hybrid = HybridCompactor(config: HybridCompactionConfig(
            maskWindow: 1,
            accumulateTurns: 1,
            tailTurns: 0,
            inConversationSummary: true
        ))
        let llm = MockSummaryLLMClient(summaryText: "Summary")

        _ = try await hybrid.compactNow(
            messages: messages,
            model: "agent-model",
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            turnContext: AgentCompactionContext(tools: [tool], prompt: AgentContext(literal: "You read."))
        )

        let requests = await llm.requests
        let request = try XCTUnwrap(requests.first)
        let masked = hybrid.compact(messages)
        XCTAssertNotEqual(masked, messages)
        XCTAssertEqual(request.messages.first, ChatMessage(role: "system", content: "You read."))
        XCTAssertEqual(Array(request.messages[1...masked.count]), masked)
        XCTAssertEqual(request.messages.count, masked.count + 2)
    }
}

/// Leaves the oldest message out of every request without folding it.
private struct DroppingCompactor: AgentContextCompactor {
    func compact(_ messages: [ChatMessage]) -> [ChatMessage] { Array(messages.dropFirst()) }
}

/// Prefixes every user message's text in requests, keeping the canonical ones as they are.
private struct RewritingCompactor: AgentContextCompactor {
    func compact(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages.map { message in
            guard message.role == "user" else { return message }
            var rewritten = message
            rewritten.content = "[rewritten] " + (message.content ?? "")
            return rewritten
        }
    }
}

private struct AgentToolWrapper: AgentTool {
    let id = "wrapper"
    let name: String
    let tool: any AgentTool
    var definitions: [AgentToolDefinition] {
        [AgentToolDefinition(name: name, description: "Wrapped", parameters: .object(["type": .string("object")]))]
    }
    func call(name: String, arguments: JSONValue) async throws -> String {
        try await tool.call(name: name, arguments: arguments)
    }
}
