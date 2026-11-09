//
//  AgentLoop.swift
//  SwiftAgent
//
//  Reusable multi-step agent loop supporting both conversational agents
//  (like the Workbench Agent Companion) and tool-calling node execution.
//

import Foundation

public enum AgentLoopError: Error, Sendable, CustomStringConvertible {
    case cancelled
    case budgetExceeded(String)
    case emptyResponse

    public var description: String {
        switch self {
        case .cancelled: return "Cancelled."
        case .budgetExceeded(let reason): return reason
        case .emptyResponse: return "The model returned no response choices."
        }
    }
}

/// Callbacks emitted during an agent turn so UI or execution hosts can stream
/// live tool activity and enforce spend caps.
public struct AgentLoopObserver: Sendable {
    public var checkBudget: (@Sendable () async -> String?)?
    public var onSpend: (@Sendable (Spend) async -> String?)?
    public var onToolCallStart: (@Sendable (String, JSONValue) async -> Void)?
    public var onToolCallComplete: (@Sendable (ToolCallTrace) async -> Void)?

    public init(
        checkBudget: (@Sendable () async -> String?)? = nil,
        onSpend: (@Sendable (Spend) async -> String?)? = nil,
        onToolCallStart: (@Sendable (String, JSONValue) async -> Void)? = nil,
        onToolCallComplete: (@Sendable (ToolCallTrace) async -> Void)? = nil
    ) {
        self.checkBudget = checkBudget
        self.onSpend = onSpend
        self.onToolCallStart = onToolCallStart
        self.onToolCallComplete = onToolCallComplete
    }
}

/// The result of running a conversational agent turn.
public struct AgentTurnResult: Sendable {
    public var reply: String
    public var messages: [ChatMessage]
    public var toolCalls: [ToolCallTrace]
    public var spend: Spend
    public var durationMs: String

    public init(reply: String, messages: [ChatMessage], toolCalls: [ToolCallTrace], spend: Spend, durationMs: String) {
        self.reply = reply
        self.messages = messages
        self.toolCalls = toolCalls
        self.spend = spend
        self.durationMs = durationMs
    }
}

public enum AgentLoop {
    /// Safety cap when an endpoint neither reports cost nor has a configured price row.
    public static let blindIterationCeiling = 60

    /// Runs a conversational turn against `provider`, dynamically refreshing
    /// the system prompt, skills, and tool definitions before each LLM completion
    /// so view-navigation tools immediately take effect mid-turn.
    ///
    /// Every request the turn makes, compaction included, carries
    /// `AgentRequestMetadata` naming `agent`, one turn ID and its round, for
    /// clients that attribute requests (see `ChatCompletionRequest.metadata`).
    /// Turn requests also carry a `ContextManifest`: where each section of the
    /// provider's `context()`, the skills catalogue and any summary checkpoint
    /// sit in the request's messages.
    public static func runConversationalTurn(
        history: [ChatMessage],
        userPrompt: String,
        model: String,
        temperature: Double = 0.2,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.none,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        provider: any AgentToolProvider,
        observer: AgentLoopObserver = AgentLoopObserver(),
        agent: AgentIdentity? = nil
    ) async throws -> AgentTurnResult {
        let clock = ContinuousClock()
        let start = clock.now
        let turnID = UUID().uuidString

        var messages = history.filter { $0.role != "system" }
        messages.append(ChatMessage(role: "user", content: userPrompt))

        var spend = Spend.zero
        var traces: [ToolCallTrace] = []
        var iterations = 0
        /// Tools whose provider reported them gone; left out of later rounds' definitions.
        var withdrawn: Set<String> = []

        while true {
            if Task.isCancelled { throw AgentLoopError.cancelled }
            if let reason = await observer.checkBudget?() {
                throw AgentLoopError.budgetExceeded(reason)
            }
            if spend.flyingBlind && iterations >= Self.blindIterationCeiling {
                throw AgentLoopError.budgetExceeded(
                    "\(model) reported no cost and has no price set — stopped after \(iterations) tool calls."
                )
            }
            iterations += 1

            var context = await provider.context()
            let skills = await provider.availableSkills()
            let skillTool = AgentSkillTool(skills: skills)

            let skillSection = AgentSkill.systemPromptSection(for: skills)
            if !skillSection.isEmpty, !context.sections.contains(where: { $0.text.contains("AVAILABLE SKILLS:") }) {
                context.append(ContextSection(id: "skills", kind: .skills, title: "Skills", stability: .session, text: skillSection))
            }
            let (systemText, systemSegments) = context.rendered(message: 0)

            var toolDefs = await provider.availableTools().filter { !withdrawn.contains($0.name) }
            if !skills.isEmpty, !toolDefs.contains(where: { $0.name == AgentSkill.loadToolName }) {
                toolDefs.append(contentsOf: skillTool.definitions)
            }
            let chatTools = toolDefs.map(\.chatTool)

            let compactionResult = try await compaction.prepareTurn(
                messages: messages,
                model: model,
                connection: connection,
                llm: AttributingLLMClient(base: llm, metadata: AgentRequestMetadata(
                    agent: agent, turnID: turnID, round: iterations, purpose: .compaction
                ))
            )
            messages = compactionResult.canonicalMessages
            if !compactionResult.spend.isEmpty {
                spend += compactionResult.spend
                if let reason = await observer.onSpend?(compactionResult.spend) {
                    throw AgentLoopError.budgetExceeded(reason)
                }
            }

            var requestMessages: [ChatMessage] = []
            var manifest = ContextManifest()
            if !systemText.isEmpty {
                requestMessages.append(ChatMessage(role: "system", content: systemText))
                manifest.segments = systemSegments
            }
            for message in compactionResult.requestMessages {
                if LLMSummaryCompactor.isCheckpoint(message), let content = message.content {
                    manifest.add(ContextSection(id: "summary", kind: .summary, title: "Summary of earlier history",
                                                stability: .session, text: content), message: requestMessages.count)
                }
                requestMessages.append(message)
            }

            let request = ChatCompletionRequest(
                model: model,
                messages: requestMessages,
                tools: chatTools.isEmpty ? nil : chatTools,
                tool_choice: chatTools.isEmpty ? nil : .string("auto"),
                temperature: temperature,
                usage: connection.requestProviderCost ? UsageRequest() : nil,
                metadata: AgentRequestMetadata(agent: agent, turnID: turnID, round: iterations, purpose: .turn, context: manifest)
            )

            let response = try await llm.complete(request, connection: connection)
            let delta = Pricing.spend(model: model, usage: response.usage, prices: connection.prices)
            spend += delta
            if let reason = await observer.onSpend?(delta) {
                throw AgentLoopError.budgetExceeded(reason)
            }

            guard let choice = response.choices.first else {
                throw AgentLoopError.emptyResponse
            }
            let message = choice.message

            if let calls = message.tool_calls, !calls.isEmpty {
                messages.append(ChatMessage(role: "assistant", content: message.content, tool_calls: calls))
                let allowedNames = Set(toolDefs.map(\.name))

                for call in calls {
                    if Task.isCancelled { throw AgentLoopError.cancelled }
                    // Some providers send "" for a call with no arguments; anything
                    // else that fails to parse is reported back rather than run.
                    let rawArgs = call.function.arguments
                    let parsedArgs = rawArgs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? .object([:]) : JSONValue.parse(rawArgs)
                    let args = parsedArgs ?? .string(rawArgs)
                    await observer.onToolCallStart?(call.function.name, args)
                    let callStart = clock.now

                    let result: String
                    if parsedArgs == nil {
                        result = "ERROR: Arguments for '\(call.function.name)' were not valid JSON, so the tool was not run. "
                            + "Retry with a JSON object matching its parameters. Received: \(summarize(rawArgs, limit: 200))"
                    } else if call.function.name == AgentSkill.loadToolName, !skills.isEmpty {
                        do {
                            result = try await skillTool.call(name: call.function.name, arguments: args)
                        } catch {
                            if error is CancellationError { throw error }
                            result = "ERROR: \(error)"
                        }
                    } else if withdrawn.contains(call.function.name) {
                        result = "ERROR: \(AgentToolUnavailableError(name: call.function.name)) "
                            + "It has been removed from your tools."
                    } else if allowedNames.contains(call.function.name) {
                        do {
                            result = try await provider.execute(name: call.function.name, arguments: args)
                        } catch let error as AgentToolUnavailableError {
                            withdrawn.insert(call.function.name)
                            result = "ERROR: \(error) It has been removed from your tools."
                        } catch {
                            if error is CancellationError { throw error }
                            result = "ERROR: \(error)"
                        }
                    } else {
                        result = "ERROR: Tool '\(call.function.name)' is not available in the current view."
                    }

                    let trace = ToolCallTrace(
                        name: shortToolName(call.function.name),
                        argsSummary: summarize(args.displayText, limit: 80),
                        resultSummary: summarize(result, limit: 100),
                        ms: formatDuration(callStart.duration(to: clock.now))
                    )
                    traces.append(trace)
                    await observer.onToolCallComplete?(trace)

                    messages.append(ChatMessage(
                        role: "tool",
                        content: result,
                        tool_call_id: call.id,
                        name: call.function.name
                    ))
                }
                continue
            }

            let reply = (message.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            messages.append(ChatMessage(role: "assistant", content: reply))
            let totalDuration = formatDuration(start.duration(to: clock.now))
            return AgentTurnResult(
                reply: reply,
                messages: messages,
                toolCalls: traces,
                spend: spend,
                durationMs: totalDuration
            )
        }
    }

    // MARK: - Formatting Helpers

    public static func shortToolName(_ qualified: String) -> String {
        guard let range = qualified.range(of: "__") else { return qualified }
        return String(qualified[range.upperBound...])
    }

    public static func summarize(_ text: String, limit: Int) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(limit)) + "…"
    }

    public static func formatDuration(_ duration: Duration) -> String {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        return String(format: "%.1fs", seconds)
    }
}

public extension AgentLoop {
    /// Compacts `history` now, between turns, with `compaction`'s summarizer (see
    /// `AgentContextCompactor.compactNow`), whatever its turn thresholds. Pass the result's
    /// `canonicalMessages` as the next turn's history.
    ///
    /// The summary request carries `AgentRequestMetadata` naming `agent` with the
    /// `.compaction` purpose, as compaction within a turn does.
    static func compact(
        history: [ChatMessage],
        model: String,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.none,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        agent: AgentIdentity? = nil
    ) async throws -> AgentCompactionResult {
        try await compaction.compactNow(
            messages: history.filter { $0.role != "system" },
            model: model,
            connection: connection,
            llm: AttributingLLMClient(base: llm, metadata: AgentRequestMetadata(
                agent: agent, turnID: UUID().uuidString, purpose: .compaction
            ))
        )
    }
}
