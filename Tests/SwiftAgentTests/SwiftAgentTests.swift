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

private struct EchoTool: AgentTool {
    let id = "echo"
    var definitions: [AgentToolDefinition] {
        [AgentToolDefinition(name: "echo", description: "Echo.", parameters: .object(["type": .string("object")]))]
    }
    func call(name: String, arguments: JSONValue) async throws -> String { "echoed" }
}

/// Makes one call of its own through the loop's client before every round.
private struct CallingCompactor: AgentContextCompactor {
    func compact(_ messages: [ChatMessage]) -> [ChatMessage] { messages }
    func prepareTurn(messages: [ChatMessage], model: String, connection: LLMSnapshot,
                     llm: any AgentLLMClient) async throws -> AgentCompactionResult {
        _ = try await llm.complete(ChatCompletionRequest(model: model, messages: [ChatMessage(role: "user", content: "summarize")]),
                                   connection: connection)
        return AgentCompactionResult(canonicalMessages: messages, requestMessages: messages)
    }
}

final class SwiftAgentTests: XCTestCase {
    func testJSONValueRoundTrip() {
        let value: JSONValue = .object(["hello": .string("world"), "count": .int(3)])
        XCTAssertEqual(value["hello"]?.stringValue, "world")
    }

    func testAgentSkillToolLoadsSkillAndListsAvailableSkills() async throws {
        let skill = AgentSkill(
            id: "build-workflow",
            name: "Building Workflows",
            description: "How to build workflows.",
            instructions: "Step 1: Add nodes.\nStep 2: Add edges."
        )
        let tool = AgentSkillTool(skills: [skill])
        XCTAssertEqual(tool.definitions.map(\.name), [AgentSkill.loadToolName])

        let loaded = try await tool.call(
            name: AgentSkill.loadToolName,
            arguments: .object(["skill": .string("build-workflow")])
        )
        XCTAssertTrue(loaded.contains("Step 1: Add nodes."))

        let missing = try await tool.call(
            name: AgentSkill.loadToolName,
            arguments: .object(["skill": .string("unknown")])
        )
        XCTAssertTrue(missing.contains("Error: unknown skill"))
    }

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
            history: [],
            userPrompt: "Help me build a workflow",
            model: "test-model",
            temperature: 0.2,
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: provider
        )

        XCTAssertEqual(result.reply, "Loaded skill and completed.")
        XCTAssertEqual(result.toolCalls.map(\.name), [AgentSkill.loadToolName])
        let requests = await llm.requests
        XCTAssertEqual(requests.count, 2)
        let firstSystem = requests.first?.messages.first?.content ?? ""
        XCTAssertTrue(firstSystem.contains("Base system prompt."))
        XCTAssertTrue(firstSystem.contains("`build-workflow`"))
        XCTAssertFalse(firstSystem.contains("Use add_node and add_edge."))

        let toolResultMessage = requests.last?.messages.first(where: { $0.role == "tool" })?.content ?? ""
        XCTAssertTrue(toolResultMessage.contains("Use add_node and add_edge."))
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
        // User message and all assistant reasoning + tool_calls remain intact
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
            ChatMessage(role: "tool", content: "Output A1\nOutput A2", tool_call_id: "c1", name: "read_a"),
            ChatMessage(role: "tool", content: "Output B1", tool_call_id: "c2", name: "read_b"),
            ChatMessage(role: "tool", content: "Skill instructions that stay unmasked", tool_call_id: "c3", name: AgentSkill.loadToolName),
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
        XCTAssertEqual(compacted[4].content, "Skill instructions that stay unmasked")
        // Turn 1 tool output is within the window and stays intact
        XCTAssertEqual(compacted[6].content, "Output C1\nOutput C2")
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

    // MARK: - Structured context

    func testTemplateRendersNamedParametersAndRecordsWhereTheyLanded() {
        let template = PromptTemplate(key: "memories", version: "2", text: "Café notes:\n{memories}\nJSON: {\"a\": 1} {missing} {memories}")
        let section = ContextSection(id: "master.memories", kind: .memory, template: template, parameters: [
            .list("memories", ["- one", "- twö"]),
            .text("unused", "kept for analytics")
        ])
        XCTAssertEqual(section.text, "Café notes:\n- one\n- twö\nJSON: {\"a\": 1} {missing} - one\n- twö")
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

    func testContextRendersSectionsInOrderAndSkipsEmptyOnes() {
        let context = AgentContext([
            ContextSection(id: "role", kind: .instructions, stability: .fixed, text: "You are a planner."),
            ContextSection(id: "empty", kind: .state, text: ""),
            ContextSection(id: "notes", kind: .memory, template: PromptTemplate(key: "notes", text: "## Notes\n{notes}"),
                           parameters: [.text("notes", "ünïcode")])
        ])
        let (text, segments) = context.rendered(message: 0)
        XCTAssertEqual(text, context.render())
        XCTAssertEqual(text, "You are a planner.\n\n## Notes\nünïcode")
        XCTAssertEqual(segments.map(\.section.id), ["role", "notes"])
        XCTAssertEqual(segments.map(\.start), [0, "You are a planner.\n\n".utf8.count])
        let manifest = ContextManifest(segments: segments)
        XCTAssertEqual(manifest.validated(against: [ChatMessage(role: "system", content: text)]), manifest)
        XCTAssertEqual(manifest.validated(against: [ChatMessage(role: "system", content: "Rewritten. " + text)]).segments.count, 0)
        XCTAssertEqual(AgentContext(literal: "Plain.").render(), "Plain.")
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
}
