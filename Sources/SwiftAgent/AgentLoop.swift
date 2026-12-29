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
        case .emptyResponse: return "The model returned an empty response."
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
    /// Called with the conversation so far, the turn's prompt included, whenever the turn has done work worth keeping:
    /// after each round of tool calls, when a turn is cancelled during one, and when a reply is cut off and will be
    /// continued. A turn that throws returns no context, so keep the latest one to remember what its tools already
    /// did. To carry on from it, run a turn over it with an empty `userContent`.
    public var onContextUpdate: (@Sendable (AgentContext) async -> Void)?
    /// Called with the reason when compaction fails or achieves nothing during a turn. The turn goes on with the
    /// history it had, and compaction is tried again some rounds later.
    public var onCompactionFailure: (@Sendable (String) async -> Void)?
    /// Called with how full the context is, counted towards its next compaction, as the turn changes it: before each
    /// request, before each `onContextUpdate` for the conversation that one carries, and when the turn ends. Not called
    /// when the compaction strategy has no such point (see `AgentContextCompactor.contextUsage`).
    public var onContextUsage: (@Sendable (ContextUsage) async -> Void)?
    /// Called as the helpers of a `delegate` call start, use tools and finish, with the `ToolCallStart.id` of that call.
    /// What helpers spend goes to `onSpend` like the turn's own spend; their tool calls come only here.
    public var onDelegation: (@Sendable (ToolCallStart.ID, DelegationEvent) async -> Void)?

    public init(
        checkBudget: (@Sendable () async -> String?)? = nil,
        onSpend: (@Sendable (Spend) async -> String?)? = nil,
        onToolCallStart: (@Sendable (String, JSONValue) async -> Void)? = nil,
        onToolCallComplete: (@Sendable (ToolCallTrace) async -> Void)? = nil,
        onToolCallStarted: (@Sendable (ToolCallStart) async -> Void)? = nil,
        onContextUpdate: (@Sendable (AgentContext) async -> Void)? = nil,
        onCompactionFailure: (@Sendable (String) async -> Void)? = nil,
        onContextUsage: (@Sendable (ContextUsage) async -> Void)? = nil,
        onDelegation: (@Sendable (ToolCallStart.ID, DelegationEvent) async -> Void)? = nil
    ) {
        self.checkBudget = checkBudget
        self.onSpend = onSpend
        self.onToolCallStart = onToolCallStart
        self.onToolCallComplete = onToolCallComplete
        self.onToolCallStarted = onToolCallStarted
        self.onContextUpdate = onContextUpdate
        self.onCompactionFailure = onCompactionFailure
        self.onContextUsage = onContextUsage
        self.onDelegation = onDelegation
    }

    /// Reports how full `context` is under `compaction`, measuring it only when someone is listening.
    func reportUsage(
        of context: AgentContext,
        under compaction: any AgentContextCompactor,
        lastPromptTokens: Int?
    ) async {
        guard let onContextUsage,
              let usage = compaction.contextUsage(of: context, lastPromptTokens: lastPromptTokens) else { return }
        await onContextUsage(usage)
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
    /// How many times a turn asks the model to go on with a reply its output limit cut off.
    static let maxReplyContinuations = 3
    /// How many times in a row a turn asks again after a reply with neither text nor tool calls.
    static let maxEmptyReplyRetries = 2
    /// How many rounds a turn waits after compaction failed or achieved nothing before paying for it again.
    static let compactionPauseRounds = 5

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
    ///
    /// `retryPolicy` applies to individual completions, including summaries and delegated turns.
    /// A retry uses the same round and never repeats tools the turn already ran.
    ///
    /// `maxIterations` caps the turn's rounds, throwing `budgetExceeded` when
    /// the model still wants another. Without it, the default, the turn runs
    /// until the model is done, the observer reports the budget spent or the
    /// task is cancelled.
    ///
    /// `delegation` offers the `delegate` tool, which gives tasks to helpers
    /// that work at the same time (see `AgentDelegation`). It takes the place
    /// of any tool of that name the provider has. What helpers spend counts in
    /// the result's `spend`.
    public static func runConversationalTurn(
        context: AgentContext,
        userPrompt: String,
        model: String,
        temperature: Double = 0.2,
        maxIterations: Int? = nil,
        maxConcurrentToolCalls: Int = 1,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.archive(),
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        retryPolicy: LLMRetryPolicy = .none,
        provider: any AgentToolProvider,
        delegation: AgentDelegation? = nil,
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
            retryPolicy: retryPolicy,
            provider: provider,
            delegation: delegation,
            observer: observer,
            agent: agent
        )
    }

    /// Runs a conversational turn whose prompt is `userContent`, so it can carry
    /// images and files as well as text. Otherwise as
    /// `runConversationalTurn(context:userPrompt:...)`.
    ///
    /// With an empty `userContent`, the turn carries on a conversation that
    /// still awaits a reply, such as the last one a failed turn gave
    /// `AgentLoopObserver.onContextUpdate`, without adding a message to it.
    public static func runConversationalTurn(
        context: AgentContext,
        userContent: [ChatContentPart],
        model: String,
        temperature: Double = 0.2,
        maxIterations: Int? = nil,
        maxConcurrentToolCalls: Int = 1,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.archive(),
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        retryPolicy: LLMRetryPolicy = .none,
        provider: any AgentToolProvider,
        delegation: AgentDelegation? = nil,
        observer: AgentLoopObserver = AgentLoopObserver(),
        agent: AgentIdentity? = nil
    ) async throws -> AgentTurnResult {
        let clock = ContinuousClock()
        let start = clock.now
        let turnID = UUID().uuidString

        var conversation = context
        conversation.beginTurn(with: userContent, turnID: turnID)

        var spend = Spend.zero
        var traces: [ToolCallTrace] = []
        var iterations = 0
        var lastPromptTokens: Int? = nil
        /// Tools whose provider reported them gone; left out of later rounds' definitions.
        var withdrawn: Set<String> = []
        /// The reply so far, when the output limit has cut it off.
        var partialReply = ""
        var continuations = 0
        var emptyReplies = 0
        /// The last round to go without compaction, after an attempt that failed.
        var compactionPausedThrough = 0
        let delegationRunner = delegation.map {
            DelegationRunner(
                delegation: $0,
                model: model,
                temperature: temperature,
                maxConcurrentToolCalls: maxConcurrentToolCalls,
                compaction: compaction,
                connection: connection,
                llm: llm,
                retryPolicy: retryPolicy,
                provider: provider,
                observer: observer,
                agent: agent
            )
        }

        while true {
            if Task.isCancelled { throw AgentLoopError.cancelled }
            if let reason = await observer.checkBudget?() {
                throw AgentLoopError.budgetExceeded(reason)
            }
            if let maxIterations, iterations >= maxIterations {
                throw AgentLoopError.budgetExceeded(
                    "Stopped after \(iterations) rounds (iteration limit reached)."
                )
            }
            iterations += 1

            let priorHistory = conversation.history
            var round = await composeRound(
                provider: provider,
                compaction: compaction,
                delegation: delegation,
                withdrawn: withdrawn
            )
            // As the last request went, so an in-conversation summary repeats its prompt and tools.
            if !round.offersArchive,
               compaction.offersArchive(projection: compaction.compact(priorHistory), canonical: priorHistory) {
                round.addArchive()
            }
            conversation.sections = round.sections
            conversation.separator = round.separator
            let skills = round.skills
            let skillTool = round.skillTool
            var toolDefs = round.tools

            let renderedSystem = conversation.render()
            var turnContext = AgentCompactionContext(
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
            if compaction.allowsModelArchiving {
                turnContext.contextMeters = conversation.entries.filter(\.isActive).map(\.contextMeter)
            }
            let compactionResult: AgentCompactionResult
            if iterations <= compactionPausedThrough {
                compactionResult = projection(of: priorHistory, by: compaction)
            } else {
                do {
                    compactionResult = try await compaction.prepareTurn(
                        messages: priorHistory,
                        model: model,
                        connection: connection,
                        llm: AttributingLLMClient(
                            base: llm,
                            metadata: AgentRequestMetadata(
                                agent: agent, turnID: turnID, round: iterations, purpose: .compaction
                            ),
                            retryPolicy: retryPolicy
                        ),
                        turnContext: turnContext
                    )
                } catch {
                    if Task.isCancelled || error is CancellationError || error is AgentLoopError { throw error }
                    // The turn can go on without compaction; losing it over a summary would lose its work too.
                    compactionPausedThrough = iterations + compactionPauseRounds
                    await observer.onCompactionFailure?("Compaction failed: \(error)")
                    compactionResult = projection(of: priorHistory, by: compaction)
                }
            }
            if compactionResult.canonicalMessages != priorHistory {
                lastPromptTokens = nil
            }
            conversation.applyCompaction(compactionResult.canonicalMessages, turnID: turnID, round: iterations)
            if !round.offersArchive, compaction.offersArchive(
                projection: compactionResult.requestMessages,
                canonical: compactionResult.canonicalMessages
            ) {
                round.addArchive()
                conversation.sections = round.sections
                toolDefs = round.tools
            }
            if !compactionResult.spend.isEmpty {
                spend += compactionResult.spend
                if let reason = await observer.onSpend?(compactionResult.spend) {
                    throw AgentLoopError.budgetExceeded(reason)
                }
                if compactionResult.canonicalMessages == priorHistory,
                   compactionResult.requestMessages == compaction.compact(priorHistory) {
                    compactionPausedThrough = iterations + compactionPauseRounds
                    await observer.onCompactionFailure?("Compaction returned no usable summary.")
                }
            }

            let usage = compaction.contextUsage(of: conversation, lastPromptTokens: lastPromptTokens)
            if let usage {
                await observer.onContextUsage?(usage)
                if compaction.allowsModelArchiving {
                    conversation.recordMeter(ContextArchiveTool.meter(
                        usage: usage,
                        spend: spend,
                        round: iterations,
                        elapsed: start.duration(to: clock.now)
                    ))
                }
            }
            let request = makeRequest(
                conversation: conversation,
                contextUsage: usage,
                projection: compactionResult.requestMessages,
                isHistorySuffix: compaction.usesSearchableHistory,
                allowsModelArchiving: compaction.allowsModelArchiving,
                tools: toolDefs.map(\.chatTool),
                model: model,
                temperature: temperature,
                connection: connection,
                agent: agent,
                turnID: turnID,
                round: iterations
            )

            let response = try await llm.complete(request, connection: connection, retryPolicy: retryPolicy)
            if let promptTokens = response.usage?.prompt_tokens, promptTokens > 0 {
                lastPromptTokens = promptTokens
            }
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
                conversation.append(
                    ChatMessage(role: "assistant", content: message.content, tool_calls: calls),
                    turnID: turnID,
                    round: iterations
                )
                emptyReplies = 0
                var outcomes: [ToolCallOutcome] = []
                do {
                    try await runToolCalls(
                        calls,
                        in: ToolRound(
                            provider: provider,
                            tools: toolDefs,
                            skills: skills,
                            skillTool: skillTool,
                            history: compaction.usesSearchableHistory || round.offersArchive
                                ? ContextHistoryTools(entries: conversation.entries.dropLast()) : nil,
                            archiveCandidates: compaction.allowsModelArchiving ? compactionResult.requestMessages : nil,
                            loadedSkillIDs: AgentSkillTool.loadedSkillIDs(in: compactionResult.requestMessages),
                            delegation: delegationRunner,
                            observer: observer
                        ),
                        withdrawn: &withdrawn,
                        maxConcurrent: maxConcurrentToolCalls,
                        into: &outcomes
                    )
                } catch {
                    // Only cancellation and a budget helpers spent get here. The calls that finished did their work, so the host is told of them.
                    conversation.append(outcomes, answering: calls, turnID: turnID, round: iterations)
                    conversation.answerPendingToolCalls(with: AgentContext.interruptedToolResult)
                    await observer.reportUsage(of: conversation, under: compaction, lastPromptTokens: lastPromptTokens)
                    await observer.onContextUpdate?(conversation)
                    throw error
                }
                traces.append(contentsOf: outcomes.map(\.trace))
                spend += Spend.sum(outcomes.flatMap(\.delegation).map(\.spend))
                conversation.append(outcomes, answering: calls, turnID: turnID, round: iterations)
                await observer.reportUsage(of: conversation, under: compaction, lastPromptTokens: lastPromptTokens)
                await observer.onContextUpdate?(conversation)
                continue
            }

            // Asking again takes a round, so a turn on its last one returns what it has.
            let hasRoundsLeft = maxIterations.map { iterations < $0 } ?? true
            let text = message.content ?? ""
            let isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            if isEmpty, hasRoundsLeft, !choice.isFiltered {
                if emptyReplies < maxEmptyReplyRetries {
                    emptyReplies += 1
                    continue
                }
                // After tool calls, silence can be the model's way of finishing; before any, nothing was done.
                if traces.isEmpty, partialReply.isEmpty { throw AgentLoopError.emptyResponse }
            }
            if !isEmpty, hasRoundsLeft, choice.isCutOff, continuations < maxReplyContinuations {
                emptyReplies = 0
                continuations += 1
                partialReply += text
                conversation.appendCutOffReply(text, turnID: turnID, round: iterations)
                await observer.reportUsage(of: conversation, under: compaction, lastPromptTokens: lastPromptTokens)
                await observer.onContextUpdate?(conversation)
                continue
            }

            let reply = (partialReply + text).trimmingCharacters(in: .whitespacesAndNewlines)
            if partialReply.isEmpty {
                conversation.append(ChatMessage(role: "assistant", content: reply), turnID: turnID, round: iterations)
            } else if !isEmpty {
                conversation.append(ChatMessage(role: "assistant", content: text), turnID: turnID, round: iterations)
            }
            await observer.reportUsage(of: conversation, under: compaction, lastPromptTokens: lastPromptTokens)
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
        compaction: any AgentContextCompactor = AgentCompactionStrategy.archive(),
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        retryPolicy: LLMRetryPolicy = .none,
        provider: any AgentToolProvider,
        delegation: AgentDelegation? = nil,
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
            retryPolicy: retryPolicy,
            provider: provider,
            delegation: delegation,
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
        compaction: any AgentContextCompactor = AgentCompactionStrategy.archive(),
        connection: LLMSnapshot,
        provider: any AgentToolProvider,
        delegation: AgentDelegation? = nil,
        agent: AgentIdentity? = nil
    ) async -> ChatCompletionRequest {
        let turnID = UUID().uuidString
        var conversation = context
        conversation.beginTurn(with: userContent, turnID: turnID)
        var round = await composeRound(provider: provider, compaction: compaction, delegation: delegation)
        let projection = compaction.compact(conversation.history)
        if !round.offersArchive, compaction.offersArchive(projection: projection, canonical: conversation.history) {
            round.addArchive()
        }
        conversation.sections = round.sections
        conversation.separator = round.separator
        return makeRequest(
            conversation: conversation,
            contextUsage: compaction.contextUsage(of: conversation),
            projection: projection,
            isHistorySuffix: compaction.usesSearchableHistory,
            allowsModelArchiving: compaction.allowsModelArchiving,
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

    /// `history` as `compaction` sends it without calling the model: nothing folded, older results still masked.
    private static func projection(
        of history: [ChatMessage],
        by compaction: any AgentContextCompactor
    ) -> AgentCompactionResult {
        AgentCompactionResult(canonicalMessages: history, requestMessages: compaction.compact(history))
    }

    /// What a round sends besides the conversation: the provider's prompt with
    /// the skills catalogue, and its tools with the skill loader.
    struct Round {
        var sections: [ContextSection]
        var separator: String
        var tools: [AgentToolDefinition]
        var skills: [AgentSkill]
        var skillTool: AgentSkillTool

        /// Whether the round offers the archive's history tools and guidance.
        var offersArchive: Bool {
            sections.contains {
                $0.id == ArchiveCompactor.guidanceSection.id || $0.id == ContextArchiveTool.guidance.id
            }
        }

        /// Adds the history tools and the guidance for reading archived results back.
        mutating func addArchive() {
            guard !offersArchive else { return }
            sections.append(ArchiveCompactor.guidanceSection)
            tools.removeAll { ContextHistoryTools.names.contains($0.name) }
            tools.append(contentsOf: ContextHistoryTools.definitions)
        }
    }

    static func composeRound(
        provider: any AgentToolProvider,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.none,
        delegation: AgentDelegation? = nil,
        withdrawn: Set<String> = []
    ) async -> Round {
        var prompt = await provider.context()
        if let delegation, !delegation.guidance.isEmpty {
            prompt.insertByStability(delegation.guidanceSection)
        }
        let skills = await provider.availableSkills()
        let skillTool = AgentSkillTool(skills: skills)

        let skillSection = AgentSkill.systemPromptSection(for: skills)
        if !skillSection.isEmpty, !prompt.sections.contains(where: { $0.text.contains("AVAILABLE SKILLS:") }) {
            prompt.append(ContextSection(id: "skills", kind: .skills, title: "Skills", stability: .session, text: skillSection))
        }

        var tools = await provider.availableTools().filter { !withdrawn.contains($0.name) }
        if compaction.allowsModelArchiving {
            prompt.append(ContextArchiveTool.guidance)
            tools.removeAll { $0.name == ContextArchiveTool.name }
            tools.append(ContextArchiveTool.definition)
        }
        if compaction.usesSearchableHistory || compaction.allowsModelArchiving {
            tools.removeAll { ContextHistoryTools.names.contains($0.name) }
            tools.append(contentsOf: ContextHistoryTools.definitions)
        }
        if let delegation {
            tools.removeAll { $0.name == AgentDelegation.toolName }
            tools.append(delegation.definition)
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
        contextUsage: ContextUsage? = nil,
        projection: [ChatMessage],
        isHistorySuffix: Bool = false,
        allowsModelArchiving: Bool = false,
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
        for (position, original) in projection.enumerated() {
            let entry = aligned?[position]
            let message = allowsModelArchiving
                ? ContextArchiveTool.annotate(original, meter: entry?.contextMeter) : original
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
                window: aligned == nil ? nil : window,
                contextUsage: contextUsage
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
    /// cache. Without one, the summary is a standalone transcript. Pass their
    /// `delegation` too, whose tool those requests offered.
    static func compact(
        history: [ChatMessage],
        model: String,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.archive(),
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        retryPolicy: LLMRetryPolicy = .none,
        provider: (any AgentToolProvider)? = nil,
        delegation: AgentDelegation? = nil,
        agent: AgentIdentity? = nil
    ) async throws -> AgentCompactionResult {
        try await compaction.compactNow(
            messages: history.filter { $0.role != "system" },
            model: model,
            connection: connection,
            llm: AttributingLLMClient(
                base: llm,
                metadata: AgentRequestMetadata(agent: agent, turnID: UUID().uuidString, purpose: .compaction),
                retryPolicy: retryPolicy
            ),
            turnContext: await compactionContext(
                prompt: nil,
                history: history,
                compaction: compaction,
                provider: provider,
                delegation: delegation
            )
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
        compaction: any AgentContextCompactor = AgentCompactionStrategy.archive(),
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        retryPolicy: LLMRetryPolicy = .none,
        provider: (any AgentToolProvider)? = nil,
        delegation: AgentDelegation? = nil,
        agent: AgentIdentity? = nil
    ) async throws -> AgentContextCompactionResult {
        let turnID = UUID().uuidString
        let result = try await compaction.compactNow(
            messages: context.history,
            model: model,
            connection: connection,
            llm: AttributingLLMClient(
                base: llm,
                metadata: AgentRequestMetadata(agent: agent, turnID: turnID, purpose: .compaction),
                retryPolicy: retryPolicy
            ),
            turnContext: await compactionContext(
                prompt: context,
                history: context.history,
                compaction: compaction,
                provider: provider,
                delegation: delegation
            )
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
        history: [ChatMessage],
        compaction: any AgentContextCompactor,
        provider: (any AgentToolProvider)?,
        delegation: AgentDelegation?
    ) async -> AgentCompactionContext {
        guard let provider else { return AgentCompactionContext() }
        var round = await composeRound(
            provider: provider,
            compaction: compaction.allowsModelArchiving ? compaction : AgentCompactionStrategy.none,
            delegation: delegation
        )
        if !round.offersArchive,
           compaction.offersArchive(projection: compaction.compact(history), canonical: history) {
            round.addArchive()
        }
        let sent = prompt.flatMap { $0.isEmpty ? nil : $0 }
        let sections = AgentContext(
            id: prompt?.id,
            sections: sent?.sections ?? round.sections,
            separator: sent?.separator ?? round.separator,
            entries: []
        )
        let rendered = sections.render()
        var turnContext = AgentCompactionContext(
            systemPrompt: rendered.isEmpty ? nil : rendered,
            tools: round.tools.isEmpty ? nil : round.tools.map(\.chatTool),
            prompt: sections
        )
        if compaction.allowsModelArchiving {
            turnContext.contextMeters = prompt?.entries.filter(\.isActive).map(\.contextMeter)
                ?? Array(repeating: nil, count: history.count)
        }
        return turnContext
    }
}
