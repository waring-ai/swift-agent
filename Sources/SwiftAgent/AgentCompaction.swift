//
//  AgentCompaction.swift
//  SwiftAgent
//
//  Context compaction strategies for managing agent conversation history
//  before sending requests to the LLM.
//

import Foundation

/// The outcome of preparing an agent's conversation history for an LLM completion step.
public struct AgentCompactionResult: Sendable {
    /// Updated canonical messages (e.g. if an LLM summary checkpoint folded older turns).
    public var canonicalMessages: [ChatMessage]
    /// Projected messages to send in the current `ChatCompletionRequest` (e.g. with older
    /// tool observations masked).
    public var requestMessages: [ChatMessage]
    /// Any LLM spend incurred by the compaction step itself (e.g. an LLM-Summary call).
    public var spend: Spend

    public init(
        canonicalMessages: [ChatMessage],
        requestMessages: [ChatMessage],
        spend: Spend = .zero
    ) {
        self.canonicalMessages = canonicalMessages
        self.requestMessages = requestMessages
        self.spend = spend
    }
}

/// A strategy that compacts or transforms an agent's conversation history
/// before it is sent to the LLM, while keeping the canonical transcript intact
/// or folding older turns into summary checkpoints.
public protocol AgentContextCompactor: Sendable {
    /// Synchronous compaction projection (used by stateless strategies like Observation Masking).
    func compact(_ messages: [ChatMessage]) -> [ChatMessage]

    /// Asynchronous turn preparation that may optionally invoke `llm` (e.g. for LLM-Summary
    /// or Hybrid compaction) and return both updated canonical messages and projected request messages.
    func prepareTurn(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult

    /// On-demand compaction: folds everything since the last summary checkpoint into a new
    /// checkpoint now, whatever the strategy's turn thresholds, so a host can compact between
    /// turns (e.g. from a "Compact" control). Trailing user prompts stay unfolded.
    func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult
}

public extension AgentContextCompactor {
    func prepareTurn(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        AgentCompactionResult(
            canonicalMessages: messages,
            requestMessages: compact(messages),
            spend: .zero
        )
    }

    func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        try await compactNowWithDefaultSummarizer(messages: messages, model: model, connection: connection, llm: llm)
    }

    /// Strategies without a summarizer of their own fold with a default `LLMSummaryCompactor`,
    /// then project the result through `compact(_:)` as usual.
    internal func compactNowWithDefaultSummarizer(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        let folded = try await LLMSummaryCompactor().compactNow(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm
        )
        return AgentCompactionResult(
            canonicalMessages: folded.canonicalMessages,
            requestMessages: compact(folded.canonicalMessages),
            spend: folded.spend
        )
    }
}

// MARK: - Observation Masking

/// Configuration for the environment Observation Masking strategy
/// (Lindenbauer et al., "The Complexity Trap", arXiv:2508.21433v3).
///
/// Preserves the full history of reasoning and tool-call actions (`user` and `assistant`
/// messages), while replacing `role == "tool"` observations older than `window`
/// tool-calling turns with a compact placeholder.
public struct ObservationMaskingConfig: Codable, Sendable, Equatable {
    /// Rolling window size `M` in tool-calling turns. Tool outputs from the most
    /// recent `window` tool-calling turns are kept in full; older tool outputs are masked.
    public var window: Int
    /// Minimum character count before an observation is masked. Observations shorter
    /// than or equal to this threshold are kept as-is to avoid replacing tiny outputs
    /// with a longer placeholder.
    public var minCharactersToMask: Int
    /// Tool names whose observations are never masked (e.g. progressive-disclosure
    /// `load_skill` outputs that provide ongoing instructions).
    public var exemptToolNames: Set<String>
    /// How many tool-calling turns the masking boundary moves at a time. With 1 the boundary moves every turn, so
    /// each request rewrites one earlier observation; a larger step keeps between `window` and
    /// `window + step - 1` turns in full and rewrites earlier messages only once every `step` turns, which keeps
    /// the conversation a stable prefix for providers that resume requests or cache prompts.
    public var step: Int

    public static let defaultWindow = 10

    public init(
        window: Int = Self.defaultWindow,
        minCharactersToMask: Int = 0,
        exemptToolNames: Set<String> = [AgentSkill.loadToolName],
        step: Int = 1
    ) {
        self.window = max(0, window)
        self.minCharactersToMask = max(0, minCharactersToMask)
        self.exemptToolNames = exemptToolNames
        self.step = max(1, step)
    }

    private enum CodingKeys: String, CodingKey {
        case window, minCharactersToMask, exemptToolNames, step
    }

    /// A configuration saved before `step` existed decodes as moving every turn.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        window = max(0, try container.decode(Int.self, forKey: .window))
        minCharactersToMask = max(0, try container.decode(Int.self, forKey: .minCharactersToMask))
        exemptToolNames = try container.decode(Set<String>.self, forKey: .exemptToolNames)
        step = max(1, try container.decodeIfPresent(Int.self, forKey: .step) ?? 1)
    }
}

/// Concrete compactor implementing rolling-window environment Observation Masking.
public struct ObservationMaskingCompactor: AgentContextCompactor, Codable, Sendable, Equatable {
    public var config: ObservationMaskingConfig

    public init(config: ObservationMaskingConfig = ObservationMaskingConfig()) {
        self.config = config
    }

    public init(
        window: Int = ObservationMaskingConfig.defaultWindow,
        minCharactersToMask: Int = 0,
        exemptToolNames: Set<String> = [AgentSkill.loadToolName],
        step: Int = 1
    ) {
        self.config = ObservationMaskingConfig(
            window: window,
            minCharactersToMask: minCharactersToMask,
            exemptToolNames: exemptToolNames,
            step: step
        )
    }

    public func compact(_ messages: [ChatMessage]) -> [ChatMessage] {
        guard !messages.isEmpty else { return [] }

        // Group tool messages by their owning tool-calling turn T_i.
        // An assistant message with non-empty `tool_calls` begins a new tool-calling turn,
        // and any subsequent `role == "tool"` messages belong to that turn until the next
        // assistant tool-calling turn (or user/assistant message).
        var messageTurnIndex = Array<Int?>(repeating: nil, count: messages.count)
        var currentTurnIndex: Int? = nil
        var totalToolTurns = 0

        for (idx, msg) in messages.enumerated() {
            if msg.role == "assistant", let calls = msg.tool_calls, !calls.isEmpty {
                currentTurnIndex = totalToolTurns
                totalToolTurns += 1
            } else if msg.role == "tool" {
                if let activeTurn = currentTurnIndex {
                    messageTurnIndex[idx] = activeTurn
                } else {
                    // Orphan tool message at the start of a slice: treat as its own turn.
                    messageTurnIndex[idx] = totalToolTurns
                    totalToolTurns += 1
                }
            } else {
                currentTurnIndex = nil
            }
        }

        // The boundary moves in whole steps, so the turns it has passed stay masked the same way until it moves again.
        let overflow = totalToolTurns - max(0, config.window)
        let cutoffTurn = overflow > 0 ? overflow / max(1, config.step) * max(1, config.step) : 0
        guard cutoffTurn > 0 else { return messages }

        var compacted: [ChatMessage] = []
        compacted.reserveCapacity(messages.count)

        for (idx, msg) in messages.enumerated() {
            guard msg.role == "tool",
                  let turnIdx = messageTurnIndex[idx],
                  turnIdx < cutoffTurn else {
                compacted.append(msg)
                continue
            }

            if let toolName = msg.name, config.exemptToolNames.contains(toolName) {
                compacted.append(msg)
                continue
            }

            let content = msg.content ?? ""
            if content.count <= config.minCharactersToMask {
                compacted.append(msg)
                continue
            }

            let placeholder = Self.placeholder(for: content)
            guard placeholder.count < content.count else {
                compacted.append(msg)
                continue
            }

            var masked = msg
            masked.parts = [.text(placeholder)]
            compacted.append(masked)
        }

        return compacted
    }

    /// Produces a concise placeholder for a masked tool observation matching the
    /// SWE-agent / Complexity Trap formulation.
    public static func placeholder(for content: String) -> String {
        let lineCount = max(1, content.split(separator: "\n", omittingEmptySubsequences: false).count)
        let unit = lineCount == 1 ? "line" : "lines"
        return "Previous \(lineCount) \(unit) omitted for brevity."
    }
}

// MARK: - LLM Summarization

/// Configuration for trajectory summarization (`LLM-Summary`, Section 3.2 of arXiv:2508.21433v3).
///
/// Triggers when the number of tool-calling turns since the start (or since the last summary
/// checkpoint) reaches `accumulateTurns + tailTurns` (`N + M`). Summarizes the older `N`
/// turns into a single structured checkpoint message while preserving the initial user context
/// and the most recent `tailTurns` (`M`) turns unaltered.
public struct LLMSummaryConfig: Codable, Sendable, Equatable {
    /// Number of tool-calling turns `N` to accumulate before summarizing.
    public var accumulateTurns: Int
    /// Number of trailing tool-calling turns `M` kept unaltered after a summary checkpoint.
    public var tailTurns: Int
    /// Optional model override `π'` for generating summaries. When `nil`, uses the active turn's model.
    public var summarizerModel: String?
    /// Optional custom system prompt for the summarizer LLM.
    public var customPrompt: String?
    /// Whether the conversation's first user message (`o_user`) stays verbatim ahead of the
    /// checkpoint. When `false`, it is folded into the summary with everything else, so the
    /// checkpoint leads the compacted history.
    public var preservesInitialUserMessage: Bool

    public static let defaultAccumulateTurns = 21
    public static let defaultHybridAccumulateTurns = 43
    public static let defaultTailTurns = 10

    public init(
        accumulateTurns: Int = Self.defaultAccumulateTurns,
        tailTurns: Int = Self.defaultTailTurns,
        summarizerModel: String? = nil,
        customPrompt: String? = nil,
        preservesInitialUserMessage: Bool = true
    ) {
        self.accumulateTurns = max(1, accumulateTurns)
        self.tailTurns = max(0, tailTurns)
        self.summarizerModel = summarizerModel
        self.customPrompt = customPrompt
        self.preservesInitialUserMessage = preservesInitialUserMessage
    }

    private enum CodingKeys: String, CodingKey {
        case accumulateTurns, tailTurns, summarizerModel, customPrompt, preservesInitialUserMessage
    }

    /// Configurations encoded before `preservesInitialUserMessage` existed decode as preserving it.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            accumulateTurns: try container.decode(Int.self, forKey: .accumulateTurns),
            tailTurns: try container.decode(Int.self, forKey: .tailTurns),
            summarizerModel: try container.decodeIfPresent(String.self, forKey: .summarizerModel),
            customPrompt: try container.decodeIfPresent(String.self, forKey: .customPrompt),
            preservesInitialUserMessage: try container.decodeIfPresent(Bool.self, forKey: .preservesInitialUserMessage)
                ?? true
        )
    }
}

/// Concrete compactor implementing `LLM-Summary` trajectory folding.
public struct LLMSummaryCompactor: AgentContextCompactor, Codable, Sendable, Equatable {
    public static let checkpointHeader = "[CONTEXT SUMMARY CHECKPOINT]"

    /// Structured state-tracking prompt adapted from Appendix A.3 of arXiv:2508.21433v3.
    public static let defaultSummarizerSystemPrompt = """
    You are maintaining a context-aware state summary for an interactive agent. \
    You will be given a list of history events (and optionally a previous summary checkpoint) \
    and asked to produce an updated structured summary covering everything up to the cutoff point.

    Preserve critical details such as file paths, identifiers, error messages, tool names, and decisions. \
    Format your response using the following sections:

    <USER_CONTEXT>
    Preserve essential user requirements, goals, and clarifications in concise form.
    </USER_CONTEXT>

    <COMPLETED>
    Tasks, tool calls, and milestones completed so far, with key outcomes.
    </COMPLETED>

    <PENDING>
    Tasks or follow-up steps that still need to be completed.
    </PENDING>

    <CURRENT_STATE>
    Current state of the environment, project, workflow, or resources modified or inspected.
    </CURRENT_STATE>
    """

    public var config: LLMSummaryConfig

    public init(config: LLMSummaryConfig = LLMSummaryConfig()) {
        self.config = config
    }

    public init(
        accumulateTurns: Int = LLMSummaryConfig.defaultAccumulateTurns,
        tailTurns: Int = LLMSummaryConfig.defaultTailTurns,
        summarizerModel: String? = nil,
        customPrompt: String? = nil,
        preservesInitialUserMessage: Bool = true
    ) {
        self.config = LLMSummaryConfig(
            accumulateTurns: accumulateTurns,
            tailTurns: tailTurns,
            summarizerModel: summarizerModel,
            customPrompt: customPrompt,
            preservesInitialUserMessage: preservesInitialUserMessage
        )
    }

    public func compact(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages
    }

    public func prepareTurn(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        guard !messages.isEmpty else {
            return AgentCompactionResult(canonicalMessages: [], requestMessages: [], spend: .zero)
        }

        // Locate the most recent summary checkpoint, if any.
        let lastCheckpointIndex = messages.lastIndex(where: { Self.isCheckpoint($0) })
        let searchStartIndex = (lastCheckpointIndex ?? -1) + 1

        // Identify the start message index of each tool-calling turn after `lastCheckpointIndex`.
        var turnStartIndices: [Int] = []
        if searchStartIndex < messages.count {
            for idx in searchStartIndex..<messages.count {
                let msg = messages[idx]
                if msg.role == "assistant", let calls = msg.tool_calls, !calls.isEmpty {
                    turnStartIndices.append(idx)
                }
            }
        }

        let threshold = config.accumulateTurns + config.tailTurns
        guard turnStartIndices.count >= threshold else {
            return AgentCompactionResult(
                canonicalMessages: messages,
                requestMessages: messages,
                spend: .zero
            )
        }

        // Determine the slice boundary: keep the trailing `tailTurns` turns intact,
        // and never fold trailing user messages that follow the last tool-calling turn.
        let tailStartTurnPos = turnStartIndices.count - config.tailTurns
        let sliceEndExclusive: Int
        if config.tailTurns == 0 {
            var end = messages.count
            if let lastTurnStart = turnStartIndices.last {
                while end > lastTurnStart,
                      messages[end - 1].role == "user",
                      !Self.isCheckpoint(messages[end - 1]) {
                    end -= 1
                }
            }
            sliceEndExclusive = end
        } else {
            sliceEndExclusive = turnStartIndices[tailStartTurnPos]
        }

        return try await fold(
            messages,
            lastCheckpointIndex: lastCheckpointIndex,
            sliceEndExclusive: sliceEndExclusive,
            model: model,
            connection: connection,
            llm: llm
        )
    }

    public func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        let lastCheckpointIndex = messages.lastIndex(where: { Self.isCheckpoint($0) })
        // Fold through the end of the conversation, except trailing user prompts still awaiting a reply.
        var end = messages.count
        while end > (lastCheckpointIndex ?? -1) + 1,
              messages[end - 1].role == "user",
              !Self.isCheckpoint(messages[end - 1]) {
            end -= 1
        }
        guard end > (lastCheckpointIndex ?? -1) + 1 else {
            return AgentCompactionResult(
                canonicalMessages: messages,
                requestMessages: messages,
                spend: .zero
            )
        }
        return try await fold(
            messages,
            lastCheckpointIndex: lastCheckpointIndex,
            sliceEndExclusive: end,
            model: model,
            connection: connection,
            llm: llm
        )
    }

    /// Summarizes `messages` from the last checkpoint (or after the initial user message) up to
    /// `sliceEndExclusive` into a single checkpoint. Returns `messages` unchanged when there is
    /// nothing to fold or the summarizer returns nothing.
    private func fold(
        _ messages: [ChatMessage],
        lastCheckpointIndex: Int?,
        sliceEndExclusive: Int,
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        // Preserve initial user message(s) at the very beginning of the conversation (`o_user`).
        let firstUserIndex = messages.firstIndex(where: { $0.role == "user" && !Self.isCheckpoint($0) })
        let sliceStart: Int
        if !config.preservesInitialUserMessage {
            // Fold from the very start: the first user message, and any earlier checkpoint, go into the summary.
            sliceStart = 0
        } else if let lastCheckpointIndex {
            sliceStart = lastCheckpointIndex
        } else if let firstUserIndex, firstUserIndex < sliceEndExclusive {
            sliceStart = firstUserIndex + 1
        } else {
            sliceStart = 0
        }

        guard sliceStart < sliceEndExclusive else {
            return AgentCompactionResult(
                canonicalMessages: messages,
                requestMessages: messages,
                spend: .zero
            )
        }

        let sliceToSummarize = Array(messages[sliceStart..<sliceEndExclusive])
        guard sliceToSummarize.contains(where: { !Self.isCheckpoint($0) }) else {
            return AgentCompactionResult(
                canonicalMessages: messages,
                requestMessages: messages,
                spend: .zero
            )
        }
        // When the first user message is folded it is already among the events, so it isn't repeated as the goal.
        let initialUserContext = config.preservesInitialUserMessage
            ? firstUserIndex.map { messages[$0].content ?? "" } ?? ""
            : ""
        let transcriptText = Self.renderTranscript(
            initialUserContext: initialUserContext,
            slice: sliceToSummarize
        )

        let summaryModel = (config.summarizerModel?.isEmpty == false) ? config.summarizerModel! : model
        let systemPrompt = config.customPrompt ?? Self.defaultSummarizerSystemPrompt

        let summaryRequest = ChatCompletionRequest(
            model: summaryModel,
            messages: [
                ChatMessage(role: "system", content: systemPrompt),
                ChatMessage(role: "user", content: transcriptText)
            ],
            tools: nil,
            tool_choice: nil,
            temperature: 0.0,
            usage: connection.requestProviderCost ? UsageRequest() : nil
        )

        let response = try await llm.complete(summaryRequest, connection: connection)
        let summarySpend = Pricing.spend(model: summaryModel, usage: response.usage, prices: connection.prices)
        let summaryBody = (response.choices.first?.message.content ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !summaryBody.isEmpty else {
            return AgentCompactionResult(
                canonicalMessages: messages,
                requestMessages: messages,
                spend: summarySpend
            )
        }

        let checkpointMessage = ChatMessage(
            role: "user",
            content: "\(Self.checkpointHeader)\n\(summaryBody)"
        )

        var newCanonical: [ChatMessage] = []
        if sliceStart > 0 {
            newCanonical.append(contentsOf: messages[0..<sliceStart])
        }
        newCanonical.append(checkpointMessage)
        if sliceEndExclusive < messages.count {
            newCanonical.append(contentsOf: messages[sliceEndExclusive..<messages.count])
        }

        return AgentCompactionResult(
            canonicalMessages: newCanonical,
            requestMessages: newCanonical,
            spend: summarySpend
        )
    }

    public static func isCheckpoint(_ message: ChatMessage) -> Bool {
        guard message.role == "user", let content = message.content else { return false }
        return content.hasPrefix(checkpointHeader)
    }

    internal static func renderTranscript(initialUserContext: String, slice: [ChatMessage]) -> String {
        var parts: [String] = []
        if !initialUserContext.isEmpty {
            parts.append("INITIAL USER GOAL:\n\(initialUserContext)")
        }
        parts.append("EVENTS TO SUMMARIZE:")
        for (idx, msg) in slice.enumerated() {
            if isCheckpoint(msg) {
                parts.append("<PREVIOUS_SUMMARY>\n\(msg.content ?? "")\n</PREVIOUS_SUMMARY>")
                continue
            }
            var entry = "<EVENT id=\"\(idx + 1)\" role=\"\(msg.role)\""
            if let name = msg.name {
                entry += " tool=\"\(name)\""
            }
            entry += ">\n"
            if let content = msg.content, !content.isEmpty {
                entry += content + "\n"
            }
            for part in msg.parts ?? [] {
                switch part {
                case .text: continue
                case .image(let attachment): entry += "[image: \(attachmentLabel(attachment))]\n"
                case .file(let attachment): entry += "[file: \(attachmentLabel(attachment))]\n"
                }
            }
            if let calls = msg.tool_calls, !calls.isEmpty {
                for call in calls {
                    entry += "ToolCall: \(call.function.name)(\(call.function.arguments))\n"
                }
            }
            entry += "</EVENT>"
            parts.append(entry)
        }
        return parts.joined(separator: "\n\n")
    }

    /// An attachment as the summarizer reads it: its name or media type, since
    /// the summary request is text only.
    private static func attachmentLabel(_ attachment: ChatAttachment) -> String {
        [attachment.name, attachment.mimeType].compactMap { $0 }.joined(separator: ", ").nonEmpty ?? "attachment"
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Hybrid Compaction (Observation Masking + Deferred LLM-Summary)

/// Configuration for the Hybrid context compaction strategy (Section 5.3 of arXiv:2508.21433v3).
///
/// Combines rolling-window Observation Masking (`W = 10`) on every turn with deferred
/// `LLM-Summary` (`N = 43, M = 10`) as a ceiling on unbounded trajectory growth.
/// When `LLM-Summary` triggers, the **unmasked** canonical messages are passed to the summarizer.
public struct HybridCompactionConfig: Codable, Sendable, Equatable {
    public var masking: ObservationMaskingConfig
    public var summary: LLMSummaryConfig

    public init(
        masking: ObservationMaskingConfig = ObservationMaskingConfig(window: ObservationMaskingConfig.defaultWindow),
        summary: LLMSummaryConfig = LLMSummaryConfig(
            accumulateTurns: LLMSummaryConfig.defaultHybridAccumulateTurns,
            tailTurns: LLMSummaryConfig.defaultTailTurns
        )
    ) {
        self.masking = masking
        self.summary = summary
    }

    public init(
        maskWindow: Int = ObservationMaskingConfig.defaultWindow,
        maskStep: Int = 1,
        minCharactersToMask: Int = 0,
        exemptToolNames: Set<String> = [AgentSkill.loadToolName],
        accumulateTurns: Int = LLMSummaryConfig.defaultHybridAccumulateTurns,
        tailTurns: Int = LLMSummaryConfig.defaultTailTurns,
        summarizerModel: String? = nil,
        customPrompt: String? = nil,
        preservesInitialUserMessage: Bool = true
    ) {
        self.masking = ObservationMaskingConfig(
            window: maskWindow,
            minCharactersToMask: minCharactersToMask,
            exemptToolNames: exemptToolNames,
            step: maskStep
        )
        self.summary = LLMSummaryConfig(
            accumulateTurns: accumulateTurns,
            tailTurns: tailTurns,
            summarizerModel: summarizerModel,
            customPrompt: customPrompt,
            preservesInitialUserMessage: preservesInitialUserMessage
        )
    }
}

/// Concrete compactor implementing Hybrid Observation Masking + LLM Summarization.
public struct HybridCompactor: AgentContextCompactor, Codable, Sendable, Equatable {
    public var config: HybridCompactionConfig

    public init(config: HybridCompactionConfig = HybridCompactionConfig()) {
        self.config = config
    }

    public func compact(_ messages: [ChatMessage]) -> [ChatMessage] {
        ObservationMaskingCompactor(config: config.masking).compact(messages)
    }

    public func prepareTurn(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        // Step 1: Run LLM-Summary over the UNMASKED canonical messages if the N + M turn threshold is reached.
        let summaryResult = try await LLMSummaryCompactor(config: config.summary).prepareTurn(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm
        )

        // Step 2: Apply rolling-window Observation Masking to the resulting canonical messages for the request.
        let maskedRequestMessages = ObservationMaskingCompactor(config: config.masking)
            .compact(summaryResult.canonicalMessages)

        return AgentCompactionResult(
            canonicalMessages: summaryResult.canonicalMessages,
            requestMessages: maskedRequestMessages,
            spend: summaryResult.spend
        )
    }

    public func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        let summaryResult = try await LLMSummaryCompactor(config: config.summary).compactNow(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm
        )
        return AgentCompactionResult(
            canonicalMessages: summaryResult.canonicalMessages,
            requestMessages: ObservationMaskingCompactor(config: config.masking).compact(summaryResult.canonicalMessages),
            spend: summaryResult.spend
        )
    }
}

// MARK: - Unified Strategy Enum

/// Built-in context compaction strategies that can be configured on an agent loop
/// or toggled at runtime.
public enum AgentCompactionStrategy: AgentContextCompactor, Codable, Sendable, Equatable {
    /// Raw agent baseline: retains all messages and tool observations in full.
    case none
    /// Rolling-window environment Observation Masking (`f_mask(τ, M)`).
    case observationMasking(ObservationMaskingConfig)
    /// Trajectory folding via an LLM summarizer (`LLM-Summary`) after `N + M` turns.
    case llmSummary(LLMSummaryConfig)
    /// Hybrid strategy combining immediate Observation Masking (`W`) with deferred `LLM-Summary` (`N, M`).
    case hybrid(HybridCompactionConfig)

    /// Convenience factory for Observation Masking with default or custom parameters.
    public static func observationMasking(
        window: Int = ObservationMaskingConfig.defaultWindow,
        minCharactersToMask: Int = 0,
        exemptToolNames: Set<String> = [AgentSkill.loadToolName],
        step: Int = 1
    ) -> AgentCompactionStrategy {
        .observationMasking(
            ObservationMaskingConfig(
                window: window,
                minCharactersToMask: minCharactersToMask,
                exemptToolNames: exemptToolNames,
                step: step
            )
        )
    }

    /// Convenience factory for LLM-Summary with default (`N = 21, M = 10`) or custom parameters.
    public static func llmSummary(
        accumulateTurns: Int = LLMSummaryConfig.defaultAccumulateTurns,
        tailTurns: Int = LLMSummaryConfig.defaultTailTurns,
        summarizerModel: String? = nil,
        customPrompt: String? = nil,
        preservesInitialUserMessage: Bool = true
    ) -> AgentCompactionStrategy {
        .llmSummary(
            LLMSummaryConfig(
                accumulateTurns: accumulateTurns,
                tailTurns: tailTurns,
                summarizerModel: summarizerModel,
                customPrompt: customPrompt,
                preservesInitialUserMessage: preservesInitialUserMessage
            )
        )
    }

    /// Convenience factory for Hybrid Observation Masking + LLM-Summary with default
    /// (`W = 10, N = 43, M = 10`) or custom parameters.
    public static func hybrid(
        maskWindow: Int = ObservationMaskingConfig.defaultWindow,
        maskStep: Int = 1,
        minCharactersToMask: Int = 0,
        exemptToolNames: Set<String> = [AgentSkill.loadToolName],
        accumulateTurns: Int = LLMSummaryConfig.defaultHybridAccumulateTurns,
        tailTurns: Int = LLMSummaryConfig.defaultTailTurns,
        summarizerModel: String? = nil,
        customPrompt: String? = nil,
        preservesInitialUserMessage: Bool = true
    ) -> AgentCompactionStrategy {
        .hybrid(
            HybridCompactionConfig(
                maskWindow: maskWindow,
                maskStep: maskStep,
                minCharactersToMask: minCharactersToMask,
                exemptToolNames: exemptToolNames,
                accumulateTurns: accumulateTurns,
                tailTurns: tailTurns,
                summarizerModel: summarizerModel,
                customPrompt: customPrompt,
                preservesInitialUserMessage: preservesInitialUserMessage
            )
        )
    }

    public func compact(_ messages: [ChatMessage]) -> [ChatMessage] {
        switch self {
        case .none:
            return messages
        case .observationMasking(let config):
            return ObservationMaskingCompactor(config: config).compact(messages)
        case .llmSummary(let config):
            return LLMSummaryCompactor(config: config).compact(messages)
        case .hybrid(let config):
            return HybridCompactor(config: config).compact(messages)
        }
    }

    public func prepareTurn(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        switch self {
        case .none:
            return AgentCompactionResult(canonicalMessages: messages, requestMessages: messages, spend: .zero)
        case .observationMasking(let config):
            return try await ObservationMaskingCompactor(config: config).prepareTurn(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm
            )
        case .llmSummary(let config):
            return try await LLMSummaryCompactor(config: config).prepareTurn(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm
            )
        case .hybrid(let config):
            return try await HybridCompactor(config: config).prepareTurn(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm
            )
        }
    }

    public func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        switch self {
        case .none, .observationMasking:
            return try await compactNowWithDefaultSummarizer(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm
            )
        case .llmSummary(let config):
            return try await LLMSummaryCompactor(config: config).compactNow(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm
            )
        case .hybrid(let config):
            return try await HybridCompactor(config: config).compactNow(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm
            )
        }
    }
}
