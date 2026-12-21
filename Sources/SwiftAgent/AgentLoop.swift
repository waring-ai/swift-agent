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
///
/// A round's tool calls start in the order the model made them. When the turn
/// runs calls concurrently (`maxConcurrentToolCalls` above 1), several can be
/// running at once and they complete in the order they finish. Match each
/// `ToolCallTrace` to its start by `ToolCallStart.id`; `onToolCallStart`
/// carries no id and suits only turns that run one call at a time.
public struct AgentLoopObserver: Sendable {
    public var checkBudget: (@Sendable () async -> String?)?
    public var onSpend: (@Sendable (Spend) async -> String?)?
    public var onToolCallStart: (@Sendable (String, JSONValue) async -> Void)?
    public var onToolCallComplete: (@Sendable (ToolCallTrace) async -> Void)?
    /// Called as each tool call starts, after `onToolCallStart`, with the id its trace will carry.
    public var onToolCallStarted: (@Sendable (ToolCallStart) async -> Void)?

    public init(
        checkBudget: (@Sendable () async -> String?)? = nil,
        onSpend: (@Sendable (Spend) async -> String?)? = nil,
        onToolCallStart: (@Sendable (String, JSONValue) async -> Void)? = nil,
        onToolCallComplete: (@Sendable (ToolCallTrace) async -> Void)? = nil,
        onToolCallStarted: (@Sendable (ToolCallStart) async -> Void)? = nil
    ) {
        self.checkBudget = checkBudget
        self.onSpend = onSpend
        self.onToolCallStart = onToolCallStart
        self.onToolCallComplete = onToolCallComplete
        self.onToolCallStarted = onToolCallStarted
    }
}

/// The result of running a conversational agent turn. `context` is the
/// conversation with the turn's entries added, to pass to the next turn;
/// `messages` is its `history`.
public struct AgentTurnResult: Sendable {
    public var reply: String
    public var messages: [ChatMessage]
    public var toolCalls: [ToolCallTrace]
    public var spend: Spend
    public var durationMs: String
    public var context: AgentContext

    public init(
        reply: String,
        messages: [ChatMessage],
        toolCalls: [ToolCallTrace],
        spend: Spend,
        durationMs: String,
        context: AgentContext? = nil
    ) {
        self.reply = reply
        self.messages = messages
        self.toolCalls = toolCalls
        self.spend = spend
        self.durationMs = durationMs
        self.context = context ?? AgentContext(history: messages)
    }
}

/// The outcome of compacting a conversation between turns.
public struct AgentContextCompactionResult: Sendable {
    /// The conversation with folded entries marked summarized and the summary added.
    public var context: AgentContext
    public var spend: Spend
    /// Whether anything was folded.
    public var didCompact: Bool

    public init(context: AgentContext, spend: Spend, didCompact: Bool) {
        self.context = context
        self.spend = spend
        self.didCompact = didCompact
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
    /// provider's `context()`, the skills catalogue, any summary checkpoint
    /// and any host-described update sit in the request's messages. They also
    /// carry the conversation and which of its entries the request sends.
    ///
    /// `context` is the conversation so far; its sections are replaced each
    /// round by the provider's. The turn's prompt, the model's messages and
    /// the tool results are added to it as entries naming the turn and round,
    /// and the result's `context` is the conversation to continue from.
    ///
    /// `maxConcurrentToolCalls` above 1 lets a round's consecutive calls to
    /// read-only tools (`AgentToolDefinition.isReadOnly`) run with up to that
    /// many in flight; any other call runs alone, after the calls before it.
    /// Results reach the conversation in the order the model made the calls
    /// either way. At 1, the default, calls run one at a time.
    public static func runConversationalTurn(
        context: AgentContext,
        userPrompt: String,
        model: String,
        temperature: Double = 0.2,
        maxIterations: Int? = nil,
        maxConcurrentToolCalls: Int = 1,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.none,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        provider: any AgentToolProvider,
        observer: AgentLoopObserver = AgentLoopObserver(),
        agent: AgentIdentity? = nil
    ) async throws -> AgentTurnResult {
        try await runConversationalTurn(
            context: context,
            userContent: [.text(userPrompt)],
            model: model,
            temperature: temperature,
            maxIterations: maxIterations,
            maxConcurrentToolCalls: maxConcurrentToolCalls,
            compaction: compaction,
            connection: connection,
            llm: llm,
            provider: provider,
            observer: observer,
            agent: agent
        )
    }

    /// Runs a conversational turn whose prompt is `userContent`, so it can carry
    /// images and files as well as text. Otherwise as
    /// `runConversationalTurn(context:userPrompt:...)`.
    public static func runConversationalTurn(
        context: AgentContext,
        userContent: [ChatContentPart],
        model: String,
        temperature: Double = 0.2,
        maxIterations: Int? = nil,
        maxConcurrentToolCalls: Int = 1,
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

        var conversation = context
        conversation.answerPendingToolCalls()
        conversation.append(ChatMessage(role: "user", parts: userContent), turnID: turnID, round: 1)

        var spend = Spend.zero
        var turnSpend = Spend.zero
        var traces: [ToolCallTrace] = []
        var iterations = 0
        var lastPromptTokens: Int? = nil
        /// Tools whose provider reported them gone; left out of later rounds' definitions.
        var withdrawn: Set<String> = []

        while true {
            if Task.isCancelled { throw AgentLoopError.cancelled }
            if let reason = await observer.checkBudget?() {
                throw AgentLoopError.budgetExceeded(reason)
            }
            let hasBudgetObserver = observer.checkBudget != nil || observer.onSpend != nil
            if turnSpend.flyingBlind && iterations >= (maxIterations ?? Self.blindIterationCeiling) {
                throw AgentLoopError.budgetExceeded(
                    "\(model) reported no cost and has no price set — stopped after \(iterations) tool calls."
                )
            }
            let ceiling = maxIterations ?? (hasBudgetObserver ? nil : Self.blindIterationCeiling)
            if let ceiling, iterations >= ceiling {
                throw AgentLoopError.budgetExceeded(
                    "Stopped after \(iterations) rounds (iteration limit reached)."
                )
            }
            iterations += 1

            let round = await composeRound(provider: provider, compaction: compaction, withdrawn: withdrawn)
            conversation.sections = round.sections
            conversation.separator = round.separator
            let skills = round.skills
            let skillTool = round.skillTool
            let toolDefs = round.tools

            let priorHistory = conversation.history
            let renderedSystem = conversation.render()
            let turnContext = AgentCompactionContext(
                lastPromptTokens: lastPromptTokens,
                systemPrompt: renderedSystem.isEmpty ? nil : renderedSystem,
                tools: toolDefs.isEmpty ? nil : toolDefs.map(\.chatTool),
                prompt: AgentContext(
                    id: conversation.id,
                    sections: conversation.sections,
                    separator: conversation.separator,
                    entries: []
                )
            )
            let compactionResult = try await compaction.prepareTurn(
                messages: priorHistory,
                model: model,
                connection: connection,
                llm: AttributingLLMClient(base: llm, metadata: AgentRequestMetadata(
                    agent: agent, turnID: turnID, round: iterations, purpose: .compaction
                )),
                turnContext: turnContext
            )
            if compactionResult.canonicalMessages != priorHistory {
                lastPromptTokens = nil
            }
            conversation.applyCompaction(compactionResult.canonicalMessages, turnID: turnID, round: iterations)
            if !compactionResult.spend.isEmpty {
                spend += compactionResult.spend
                if let reason = await observer.onSpend?(compactionResult.spend) {
                    throw AgentLoopError.budgetExceeded(reason)
                }
            }

            let request = makeRequest(
                conversation: conversation,
                projection: compactionResult.requestMessages,
                isHistorySuffix: compaction.usesSearchableHistory,
                tools: toolDefs.map(\.chatTool),
                model: model,
                temperature: temperature,
                connection: connection,
                agent: agent,
                turnID: turnID,
                round: iterations
            )

            let response = try await llm.complete(request, connection: connection)
            if let promptTokens = response.usage?.prompt_tokens, promptTokens > 0 {
                lastPromptTokens = promptTokens
            }
            let delta = Pricing.spend(model: model, usage: response.usage, prices: connection.prices)
            spend += delta
            turnSpend += delta
            if let reason = await observer.onSpend?(delta) {
                throw AgentLoopError.budgetExceeded(reason)
            }

            guard let choice = response.choices.first else {
                throw AgentLoopError.emptyResponse
            }
            let message = choice.message

            if let calls = message.tool_calls, !calls.isEmpty {
                conversation.append(
                    ChatMessage(role: "assistant", content: message.content, tool_calls: calls),
                    turnID: turnID,
                    round: iterations
                )
                let outcomes = try await runToolCalls(
                    calls,
                    in: ToolRound(
                        provider: provider,
                        tools: toolDefs,
                        skills: skills,
                        skillTool: skillTool,
                        history: compaction.usesSearchableHistory
                            ? ContextHistoryTools(entries: conversation.entries.dropLast()) : nil,
                        loadedSkillIDs: AgentSkillTool.loadedSkillIDs(in: compactionResult.requestMessages),
                        observer: observer
                    ),
                    withdrawn: &withdrawn,
                    maxConcurrent: maxConcurrentToolCalls
                )
                for (call, outcome) in zip(calls, outcomes) {
                    traces.append(outcome.trace)
                    conversation.append(
                        ChatMessage(
                            role: "tool",
                            parts: outcome.result.messageParts,
                            tool_call_id: call.id,
                            name: call.function.name
                        ),
                        turnID: turnID,
                        round: iterations
                    )
                }
                continue
            }

            let reply = (message.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            conversation.append(ChatMessage(role: "assistant", content: reply), turnID: turnID, round: iterations)
            let totalDuration = formatDuration(start.duration(to: clock.now))
            return AgentTurnResult(
                reply: reply,
                messages: conversation.history,
                toolCalls: traces,
                spend: spend,
                durationMs: totalDuration,
                context: conversation
            )
        }
    }

    /// Runs a conversational turn over a conversation kept as plain messages,
    /// for hosts that haven't moved to `AgentContext`. The messages are read
    /// as `AgentContext(history:)` reads them.
    public static func runConversationalTurn(
        history: [ChatMessage],
        userPrompt: String,
        model: String,
        temperature: Double = 0.2,
        maxIterations: Int? = nil,
        maxConcurrentToolCalls: Int = 1,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.none,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        provider: any AgentToolProvider,
        observer: AgentLoopObserver = AgentLoopObserver(),
        agent: AgentIdentity? = nil
    ) async throws -> AgentTurnResult {
        try await runConversationalTurn(
            context: AgentContext(history: history),
            userPrompt: userPrompt,
            model: model,
            temperature: temperature,
            maxIterations: maxIterations,
            maxConcurrentToolCalls: maxConcurrentToolCalls,
            compaction: compaction,
            connection: connection,
            llm: llm,
            provider: provider,
            observer: observer,
            agent: agent
        )
    }

    /// The request a turn's first round would send for `userContent` now,
    /// without sending it: for previews, such as asking a prompt cache how much
    /// of the next turn it would serve. Compaction runs as its projection only
    /// (`AgentContextCompactor.compact(_:)`); summarizing needs the model and
    /// isn't run.
    public static func prepareRequest(
        context: AgentContext,
        userContent: [ChatContentPart],
        model: String,
        temperature: Double = 0.2,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.none,
        connection: LLMSnapshot,
        provider: any AgentToolProvider,
        agent: AgentIdentity? = nil
    ) async -> ChatCompletionRequest {
        let turnID = UUID().uuidString
        var conversation = context
        conversation.answerPendingToolCalls()
        conversation.append(ChatMessage(role: "user", parts: userContent), turnID: turnID, round: 1)
        let round = await composeRound(provider: provider, compaction: compaction)
        conversation.sections = round.sections
        conversation.separator = round.separator
        return makeRequest(
            conversation: conversation,
            projection: compaction.compact(conversation.history),
            isHistorySuffix: compaction.usesSearchableHistory,
            tools: round.tools.map(\.chatTool),
            model: model,
            temperature: temperature,
            connection: connection,
            agent: agent,
            turnID: turnID,
            round: 1
        )
    }

    // MARK: - Rounds

    /// What a round sends besides the conversation: the provider's prompt with
    /// the skills catalogue, and its tools with the skill loader.
    struct Round {
        var sections: [ContextSection]
        var separator: String
        var tools: [AgentToolDefinition]
        var skills: [AgentSkill]
        var skillTool: AgentSkillTool
    }

    static func composeRound(
        provider: any AgentToolProvider,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.none,
        withdrawn: Set<String> = []
    ) async -> Round {
        var prompt = await provider.context()
        let skills = await provider.availableSkills()
        let skillTool = AgentSkillTool(skills: skills)

        let skillSection = AgentSkill.systemPromptSection(for: skills)
        if !skillSection.isEmpty, !prompt.sections.contains(where: { $0.text.contains("AVAILABLE SKILLS:") }) {
            prompt.append(ContextSection(id: "skills", kind: .skills, title: "Skills", stability: .session, text: skillSection))
        }

        var tools = await provider.availableTools().filter { !withdrawn.contains($0.name) }
        if compaction.usesSearchableHistory {
            tools.removeAll { ContextHistoryTools.names.contains($0.name) }
            tools.append(contentsOf: ContextHistoryTools.definitions)
        }
        if !skills.isEmpty, !tools.contains(where: { $0.name == AgentSkill.loadToolName }) {
            tools.append(contentsOf: skillTool.definitions)
        }
        return Round(sections: prompt.sections, separator: prompt.separator, tools: tools, skills: skills,
                     skillTool: skillTool)
    }

    /// One round's request: the rendered prompt as the system message, then
    /// `projection`, the conversation's active entries as the compactor
    /// projected them. Its metadata says where each section sits and which
    /// entry each message is, with what was sent in place of any entry the
    /// compactor rewrote, so `conversation.messages(in: window)` is the
    /// request's messages.
    static func makeRequest(
        conversation: AgentContext,
        projection: [ChatMessage],
        isHistorySuffix: Bool = false,
        tools: [ChatTool],
        model: String,
        temperature: Double,
        connection: LLMSnapshot,
        agent: AgentIdentity?,
        turnID: String,
        round: Int
    ) -> ChatCompletionRequest {
        let (systemText, systemSegments) = conversation.rendered(message: 0)
        var messages: [ChatMessage] = []
        var manifest = ContextManifest()
        if !systemText.isEmpty {
            messages.append(ChatMessage(role: "system", content: systemText))
            manifest.segments = systemSegments
        }

        let aligned = isHistorySuffix
            ? Array(conversation.entries.filter(\.isActive).suffix(projection.count))
            : conversation.align(projection)
        var window = ContextWindow()
        for (position, message) in projection.enumerated() {
            let entry = aligned?[position]
            if let entry {
                window.slots.append(ContextWindow.Slot(
                    message: messages.count,
                    entryID: entry.id,
                    projection: entry.message == message ? nil : message
                ))
            }
            if let section = entry?.section {
                manifest.add(section, message: messages.count)
            } else if LLMSummaryCompactor.isCheckpoint(message), let content = message.content {
                manifest.add(ContextSection(id: "summary", kind: .summary, title: "Summary of earlier history",
                                            stability: .session, text: content), message: messages.count)
            }
            messages.append(message)
        }

        return ChatCompletionRequest(
            model: model,
            messages: messages,
            tools: tools.isEmpty ? nil : tools,
            tool_choice: tools.isEmpty ? nil : .string("auto"),
            temperature: temperature,
            usage: connection.requestProviderCost ? UsageRequest() : nil,
            metadata: AgentRequestMetadata(
                agent: agent,
                turnID: turnID,
                round: round,
                purpose: .turn,
                context: manifest,
                conversation: conversation,
                window: aligned == nil ? nil : window
            )
        )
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
    ///
    /// Pass the `provider` the conversation's turns ran with so that an
    /// in-conversation summary (`LLMSummaryConfig.inConversationSummary`) sends
    /// the turns' prompt and tools: the request is then the last turn's with the
    /// summary directive after it, and the provider serves it from its prompt
    /// cache. Without one, the summary is a standalone transcript.
    static func compact(
        history: [ChatMessage],
        model: String,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.none,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        provider: (any AgentToolProvider)? = nil,
        agent: AgentIdentity? = nil
    ) async throws -> AgentCompactionResult {
        try await compaction.compactNow(
            messages: history.filter { $0.role != "system" },
            model: model,
            connection: connection,
            llm: AttributingLLMClient(base: llm, metadata: AgentRequestMetadata(
                agent: agent, turnID: UUID().uuidString, purpose: .compaction
            )),
            turnContext: await compactionContext(prompt: nil, provider: provider)
        )
    }

    /// Compacts `context` now, between turns, as `compact(history:)` does. Nothing
    /// is removed: the folded entries are marked summarized and the summary is
    /// added where they were, named with the summary request's turn ID. Pass
    /// the result's `context` to the next turn.
    ///
    /// With the `provider` its turns ran with, an in-conversation summary sends
    /// the prompt `context` was last sent with and the provider's tools, as
    /// `compact(history:)` describes.
    static func compact(
        context: AgentContext,
        model: String,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.none,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        provider: (any AgentToolProvider)? = nil,
        agent: AgentIdentity? = nil
    ) async throws -> AgentContextCompactionResult {
        let turnID = UUID().uuidString
        let result = try await compaction.compactNow(
            messages: context.history,
            model: model,
            connection: connection,
            llm: AttributingLLMClient(base: llm, metadata: AgentRequestMetadata(
                agent: agent, turnID: turnID, purpose: .compaction
            )),
            turnContext: await compactionContext(prompt: context, provider: provider)
        )
        var compacted = context
        if compaction.usesSearchableHistory {
            compacted.retainActiveSuffix(count: result.requestMessages.count)
        } else {
            compacted.applyCompaction(result.canonicalMessages, turnID: turnID)
        }
        return AgentContextCompactionResult(
            context: compacted,
            spend: result.spend,
            didCompact: compacted.history != context.history
        )
    }

    /// What a between-turns summary knows of the turn it follows: the prompt that turn sent, which `prompt` holds
    /// when it is a context a turn has run in, else the provider's own, and the provider's tools. Nothing without a
    /// provider, so the summary is a standalone transcript.
    private static func compactionContext(
        prompt: AgentContext?,
        provider: (any AgentToolProvider)?
    ) async -> AgentCompactionContext {
        guard let provider else { return AgentCompactionContext() }
        let round = await composeRound(provider: provider)
        let sent = prompt.flatMap { $0.isEmpty ? nil : $0 }
        let sections = AgentContext(
            id: prompt?.id,
            sections: sent?.sections ?? round.sections,
            separator: sent?.separator ?? round.separator,
            entries: []
        )
        let rendered = sections.render()
        return AgentCompactionContext(
            systemPrompt: rendered.isEmpty ? nil : rendered,
            tools: round.tools.isEmpty ? nil : round.tools.map(\.chatTool),
            prompt: sections
        )
    }
}
