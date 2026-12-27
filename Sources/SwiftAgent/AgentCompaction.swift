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

/// Live context from the active turn passed into `AgentContextCompactor.prepareTurn`,
/// enabling token-threshold triggers and prompt-cache-friendly in-conversation summaries.
public struct AgentCompactionContext: Sendable, Equatable {
    /// Prompt token count reported by the previous round of this turn, if known.
    public var lastPromptTokens: Int?
    /// Rendered system prompt of the active turn, reused by in-conversation summaries to hit warm prefix caches.
    public var systemPrompt: String?
    /// Tool definitions of the active turn, reused by in-conversation summaries so prefix cache keys match.
    public var tools: [ChatTool]?
    /// The active turn's prompt as its sections, without entries. An in-conversation summary describes its request
    /// as this conversation, so a client that sends the prompt by section (Agent Portal cuts it into cache blocks
    /// there) sends the summary's prompt exactly as it sent the turn's. Its rendering stands in for `systemPrompt`.
    public var prompt: AgentContext?
    /// Feedback attached to active entries, in history order, for cache-compatible summaries.
    var contextMeters: [String?]?

    public init(
        lastPromptTokens: Int? = nil,
        systemPrompt: String? = nil,
        tools: [ChatTool]? = nil,
        prompt: AgentContext? = nil
    ) {
        self.lastPromptTokens = lastPromptTokens
        self.systemPrompt = systemPrompt
        self.tools = tools
        self.prompt = prompt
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

    /// Asynchronous turn preparation with live turn context (last reported prompt token count, system prompt,
    /// and tool definitions). Defaults to forwarding to `prepareTurn(messages:model:connection:llm:)`.
    func prepareTurn(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext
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

    /// On-demand compaction with the context of the turn the conversation was last sent in: its prompt and tools.
    /// An in-conversation summary then extends that turn's request, so the provider serves the folded history from
    /// its prompt cache. Defaults to forwarding to `compactNow(messages:model:connection:llm:)`.
    func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext
    ) async throws -> AgentCompactionResult

    /// How full `context` is, counted towards this strategy's next compaction, for a UI to show. `lastPromptTokens`
    /// is what the provider reported for the latest request, if known. Nil, the default, when there is no such point.
    /// A strategy that wraps another forwards to it.
    func contextUsage(of context: AgentContext, lastPromptTokens: Int?) -> ContextUsage?
}

public extension AgentContextCompactor {
    internal var allowsModelArchiving: Bool {
        if case .archive(let config) = self as? AgentCompactionStrategy {
            return config.allowsModelArchiving
        }
        return (self as? ArchiveCompactor)?.config.allowsModelArchiving == true
    }

    internal var usesSearchableHistory: Bool {
        if case .searchableHistory = self as? AgentCompactionStrategy { return true }
        return false
    }

    /// Whether a request that sends `projection`, with `canonical` behind it, offers the history tools along with
    /// the archive guidance: once the archive strategy has archived or summarized anything, so a conversation that
    /// never grows that large is sent exactly as without it.
    internal func offersArchive(projection: [ChatMessage], canonical: [ChatMessage]) -> Bool {
        let isArchive: Bool
        if case .archive = self as? AgentCompactionStrategy {
            isArchive = true
        } else {
            isArchive = self is ArchiveCompactor
        }
        guard isArchive else { return false }
        return projection.contains(where: ArchiveCompactor.isPointer)
            || canonical.contains(where: LLMSummaryCompactor.isCheckpoint)
    }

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

    func prepareTurn(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext
    ) async throws -> AgentCompactionResult {
        try await prepareTurn(messages: messages, model: model, connection: connection, llm: llm)
    }

    func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        try await compactNowWithDefaultSummarizer(messages: messages, model: model, connection: connection, llm: llm)
    }

    func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext
    ) async throws -> AgentCompactionResult {
        try await compactNow(messages: messages, model: model, connection: connection, llm: llm)
    }

    /// Strategies without a summarizer of their own fold with a default `LLMSummaryCompactor`,
    /// then project the result through `compact(_:)` as usual.
    internal func compactNowWithDefaultSummarizer(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext = AgentCompactionContext()
    ) async throws -> AgentCompactionResult {
        let folded = try await LLMSummaryCompactor().compactNow(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: turnContext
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

            // An image or file outweighs any placeholder, so one is masked whatever the text's length.
            let content = msg.content ?? ""
            let images = (msg.parts ?? []).filter { if case .image = $0 { true } else { false } }.count
            let files = msg.attachments.count - images
            if images + files == 0, content.count <= config.minCharactersToMask {
                compacted.append(msg)
                continue
            }

            let placeholder = Self.placeholder(for: content, images: images, files: files)
            guard images + files > 0 || placeholder.count < content.count else {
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

    /// The placeholder for a masked observation that also held `images` images and `files` files, such as
    /// "Previous 3 lines and 1 image omitted for brevity."
    public static func placeholder(for content: String, images: Int, files: Int) -> String {
        guard images + files > 0 else { return placeholder(for: content) }
        var pieces: [String] = []
        if !content.isEmpty {
            let lineCount = content.split(separator: "\n", omittingEmptySubsequences: false).count
            pieces.append("\(lineCount) \(lineCount == 1 ? "line" : "lines")")
        }
        if images > 0 {
            pieces.append("\(images) \(images == 1 ? "image" : "images")")
        }
        if files > 0 {
            pieces.append("\(files) \(files == 1 ? "file" : "files")")
        }
        let listed = pieces.count > 1
            ? pieces.dropLast().joined(separator: ", ") + " and " + (pieces.last ?? "")
            : pieces.joined()
        return "Previous \(listed) omitted for brevity."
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
    /// Optional prompt-token ceiling above which `prepareTurn` triggers a summary early,
    /// using `AgentCompactionContext.lastPromptTokens` reported by the previous round.
    public var tokenThreshold: Int?
    /// Minimum tool-calling turns that must accumulate past `tailTurns` after the last checkpoint
    /// before `tokenThreshold` can trigger again, preventing compaction thrashing when the
    /// post-compaction baseline approaches `tokenThreshold`.
    public var minTurnsBetweenSummaries: Int
    /// When `true` and summarizing with the turn's own model (`summarizerModel` is nil or equals
    /// the turn model), appends the summarization instruction onto the existing conversation prefix
    /// (carrying the turn's system prompt and tools) so providers can serve the folded history from
    /// their warm prompt cache instead of re-reading an uncached standalone transcript.
    public var inConversationSummary: Bool

    public static let defaultAccumulateTurns = 21
    public static let defaultHybridAccumulateTurns = 43
    public static let defaultTailTurns = 10

    public init(
        accumulateTurns: Int = Self.defaultAccumulateTurns,
        tailTurns: Int = Self.defaultTailTurns,
        summarizerModel: String? = nil,
        customPrompt: String? = nil,
        preservesInitialUserMessage: Bool = true,
        tokenThreshold: Int? = nil,
        minTurnsBetweenSummaries: Int = 1,
        inConversationSummary: Bool = false
    ) {
        self.accumulateTurns = max(1, accumulateTurns)
        self.tailTurns = max(0, tailTurns)
        self.summarizerModel = summarizerModel
        self.customPrompt = customPrompt
        self.preservesInitialUserMessage = preservesInitialUserMessage
        self.tokenThreshold = tokenThreshold.flatMap { $0 > 0 ? $0 : nil }
        self.minTurnsBetweenSummaries = max(1, minTurnsBetweenSummaries)
        self.inConversationSummary = inConversationSummary
    }

    private enum CodingKeys: String, CodingKey {
        case accumulateTurns, tailTurns, summarizerModel, customPrompt, preservesInitialUserMessage
        case tokenThreshold, minTurnsBetweenSummaries, inConversationSummary
    }

    /// Older encodings decode with defaults for fields added later.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            accumulateTurns: try container.decode(Int.self, forKey: .accumulateTurns),
            tailTurns: try container.decode(Int.self, forKey: .tailTurns),
            summarizerModel: try container.decodeIfPresent(String.self, forKey: .summarizerModel),
            customPrompt: try container.decodeIfPresent(String.self, forKey: .customPrompt),
            preservesInitialUserMessage: try container.decodeIfPresent(Bool.self, forKey: .preservesInitialUserMessage)
                ?? true,
            tokenThreshold: try container.decodeIfPresent(Int.self, forKey: .tokenThreshold),
            minTurnsBetweenSummaries: try container.decodeIfPresent(Int.self, forKey: .minTurnsBetweenSummaries) ?? 1,
            inConversationSummary: try container.decodeIfPresent(Bool.self, forKey: .inConversationSummary) ?? false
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
        preservesInitialUserMessage: Bool = true,
        tokenThreshold: Int? = nil,
        minTurnsBetweenSummaries: Int = 1,
        inConversationSummary: Bool = false
    ) {
        self.config = LLMSummaryConfig(
            accumulateTurns: accumulateTurns,
            tailTurns: tailTurns,
            summarizerModel: summarizerModel,
            customPrompt: customPrompt,
            preservesInitialUserMessage: preservesInitialUserMessage,
            tokenThreshold: tokenThreshold,
            minTurnsBetweenSummaries: minTurnsBetweenSummaries,
            inConversationSummary: inConversationSummary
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
        try await prepareTurn(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: AgentCompactionContext()
        )
    }

    public func prepareTurn(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext
    ) async throws -> AgentCompactionResult {
        try await prepareTurn(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: turnContext,
            projectedBy: nil
        )
    }

    /// `prepareTurn` for a strategy whose requests send messages as `projection` rewrites them, so an in-conversation
    /// summary sends the prefix as the turn did.
    func prepareTurn(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext,
        projectedBy projection: (any AgentContextCompactor)?
    ) async throws -> AgentCompactionResult {
        guard !messages.isEmpty else {
            return AgentCompactionResult(canonicalMessages: [], requestMessages: [], spend: .zero)
        }

        let lastCheckpointIndex = messages.lastIndex(where: { Self.isCheckpoint($0) })
        let turnStartIndices = Self.toolRoundStarts(in: messages)

        let turnThreshold = config.accumulateTurns + config.tailTurns
        let hitTurnThreshold = turnStartIndices.count >= turnThreshold
        let hitTokenThreshold: Bool = {
            guard let limit = config.tokenThreshold,
                  let lastPromptTokens = turnContext.lastPromptTokens,
                  lastPromptTokens >= limit
            else { return false }
            return turnStartIndices.count >= config.tailTurns + config.minTurnsBetweenSummaries
        }()
        guard hitTurnThreshold || hitTokenThreshold else {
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
            llm: llm,
            turnContext: turnContext,
            projectedBy: projection
        )
    }

    public func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        try await compactNow(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: AgentCompactionContext()
        )
    }

    public func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext
    ) async throws -> AgentCompactionResult {
        try await compactNow(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: turnContext,
            projectedBy: nil
        )
    }

    /// `compactNow` for a strategy whose requests send messages as `projection` rewrites them.
    func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext,
        projectedBy projection: (any AgentContextCompactor)?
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
            llm: llm,
            turnContext: turnContext,
            projectedBy: projection
        )
    }

    /// Summarizes `messages` from the last checkpoint (or after the initial user message) up to
    /// `sliceEndExclusive` into a single checkpoint. Returns `messages` unchanged when there is
    /// nothing to fold or the summarizer returns nothing usable: no text, a summary the output limit or a filter
    /// stopped, or tool calls. Folding history into part of a summary would lose the rest of it. An in-conversation
    /// summary answered with tool calls is asked for once more first.
    private func fold(
        _ messages: [ChatMessage],
        lastCheckpointIndex: Int?,
        sliceEndExclusive: Int,
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext,
        projectedBy projection: (any AgentContextCompactor)?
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

        let prefix = Array(messages[0..<sliceEndExclusive])
        // Without the turn's prompt or tools the request could extend no turn's, so it is a standalone transcript.
        let knowsTheTurn = turnContext.prompt != nil || turnContext.systemPrompt != nil || turnContext.tools != nil
        let useInConversation = config.inConversationSummary
            && summaryModel == model
            && knowsTheTurn
            && Self.hasBalancedToolCalls(prefix)

        let summaryRequest: ChatCompletionRequest
        var inConversationHistory: [ChatMessage]?
        if useInConversation {
            // The prefix as the turn sent it: a strategy that rewrites messages in its requests rewrites them here too,
            // as it did for the whole conversation, since projections keep one message for each.
            var sent = projection.map { Array($0.compact(messages).prefix(sliceEndExclusive)) } ?? prefix
            if let meters = turnContext.contextMeters, meters.count == messages.count {
                sent = sent.indices.map { ContextArchiveTool.annotate(sent[$0], meter: meters[$0]) }
            }
            let history = sent + [ChatMessage(
                role: "user",
                content: """
                \(systemPrompt)

                Produce the summary covering the conversation above up to this point. \
                Do not call any tools; output only the summary text.
                """
            )]
            inConversationHistory = history
            summaryRequest = Self.inConversationRequest(
                history: history,
                model: summaryModel,
                turnContext: turnContext,
                connection: connection
            )
        } else {
            summaryRequest = ChatCompletionRequest(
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
        }

        var response = try await llm.complete(summaryRequest, connection: connection)
        var summarySpend = Pricing.spend(model: summaryModel, usage: response.usage, prices: connection.prices)
        if let inConversationHistory, let refusal = Self.toolCallRefusal(for: response.choices.first) {
            // Forbidding tools with `tool_choice` or leaving them out would change the request, which costs the
            // cached history on some providers. Answering the call only adds to its end.
            let retry = Self.inConversationRequest(
                history: inConversationHistory + refusal,
                model: summaryModel,
                turnContext: turnContext,
                connection: connection
            )
            response = try await llm.complete(retry, connection: connection)
            summarySpend += Pricing.spend(model: summaryModel, usage: response.usage, prices: connection.prices)
        }
        let choice = response.choices.first
        let summaryBody = (choice?.message.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        guard let choice, !summaryBody.isEmpty, !choice.isCutOff, !choice.isFiltered,
              (choice.message.tool_calls ?? []).isEmpty
        else {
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
        // Folded partway through a turn, the question the agent is answering would only survive as the summary's
        // retelling of it, and agents then answered with a handoff instead. It stays verbatim after the checkpoint.
        if let question = Self.openQuestion(in: messages), (sliceStart..<sliceEndExclusive).contains(question) {
            newCanonical.append(messages[question])
        }
        if sliceEndExclusive < messages.count {
            newCanonical.append(contentsOf: messages[sliceEndExclusive..<messages.count])
        }

        return AgentCompactionResult(
            canonicalMessages: newCanonical,
            requestMessages: newCanonical,
            spend: summarySpend
        )
    }

    /// What to add after a summary request the model answered with tool calls, so it can be asked once more: the
    /// calls, each answered without running it. Nil when the reply has no calls or can't be continued.
    private static func toolCallRefusal(for choice: Choice?) -> [ChatMessage]? {
        guard let choice, !choice.isCutOff, !choice.isFiltered,
              let calls = choice.message.tool_calls, !calls.isEmpty
        else { return nil }
        let refusal = [choice.message] + calls.map { call in
            ChatMessage(
                role: "tool",
                content: "ERROR: Tools are not available while summarizing. Reply with only the summary text.",
                tool_call_id: call.id,
                name: call.function.name
            )
        }
        return hasBalancedToolCalls(refusal) ? refusal : nil
    }

    /// A summary request that extends the turn's own request: the turn's prompt, `history`, which is what the turn
    /// sent with the summary directive after it, and the turn's tools. Given the turn's prompt as sections, the
    /// request's metadata describes it as that conversation, so a client that sends the prompt by section sends it as
    /// it sent the turn's rounds.
    static func inConversationRequest(
        history: [ChatMessage],
        model: String,
        turnContext: AgentCompactionContext,
        connection: LLMSnapshot
    ) -> ChatCompletionRequest {
        let system = turnContext.prompt?.render() ?? turnContext.systemPrompt ?? ""
        var metadata: AgentRequestMetadata?
        if let prompt = turnContext.prompt {
            var conversation = AgentContext(id: prompt.id, history: history)
            conversation.sections = prompt.sections
            conversation.separator = prompt.separator
            metadata = AgentRequestMetadata(purpose: .compaction, conversation: conversation)
        }
        return ChatCompletionRequest(
            model: model,
            messages: (system.isEmpty ? [] : [ChatMessage(role: "system", content: system)]) + history,
            tools: turnContext.tools,
            tool_choice: nil,
            temperature: 0.0,
            usage: connection.requestProviderCost ? UsageRequest() : nil,
            metadata: metadata
        )
    }

    /// The index of the latest user message when its turn is still going: every reply since it calls tools.
    static func openQuestion(in messages: [ChatMessage]) -> Int? {
        guard let index = messages.lastIndex(where: {
            $0.role == "user" && !isCheckpoint($0) && $0.content != AgentContext.continuationNotice
        }) else { return nil }
        let answered = messages[(index + 1)...].contains { $0.role == "assistant" && ($0.tool_calls ?? []).isEmpty }
        return answered ? nil : index
    }

    /// The index of each assistant message that calls tools since the latest summary checkpoint, if any.
    static func toolRoundStarts(in messages: [ChatMessage]) -> [Int] {
        let start = messages.lastIndex(where: isCheckpoint).map { $0 + 1 } ?? 0
        return messages.indices[start...].filter {
            messages[$0].role == "assistant" && messages[$0].tool_calls?.isEmpty == false
        }
    }

    public static func isCheckpoint(_ message: ChatMessage) -> Bool {
        guard message.role == "user", let content = message.content else { return false }
        return content.hasPrefix(checkpointHeader)
    }

    /// Verifies that every assistant tool call in `slice` is answered by a matching tool result
    /// before the next non-tool message, so appending a user summary directive is wire-valid.
    internal static func hasBalancedToolCalls(_ slice: [ChatMessage]) -> Bool {
        var pending: Set<String> = []
        for msg in slice {
            switch msg.role {
            case "assistant":
                guard pending.isEmpty else { return false }
                for call in msg.tool_calls ?? [] {
                    guard !call.id.isEmpty, pending.insert(call.id).inserted else { return false }
                }
            case "tool":
                guard let id = msg.tool_call_id, pending.remove(id) != nil else { return false }
            case "user":
                guard pending.isEmpty else { return false }
            default:
                return false
            }
        }
        return pending.isEmpty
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
        preservesInitialUserMessage: Bool = true,
        tokenThreshold: Int? = nil,
        minTurnsBetweenSummaries: Int = 1,
        inConversationSummary: Bool = false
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
            preservesInitialUserMessage: preservesInitialUserMessage,
            tokenThreshold: tokenThreshold,
            minTurnsBetweenSummaries: minTurnsBetweenSummaries,
            inConversationSummary: inConversationSummary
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
        try await prepareTurn(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: AgentCompactionContext()
        )
    }

    public func prepareTurn(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext
    ) async throws -> AgentCompactionResult {
        // Step 1: Run LLM-Summary over the UNMASKED canonical messages if the turn or token threshold is reached.
        let summaryResult = try await LLMSummaryCompactor(config: config.summary).prepareTurn(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: turnContext,
            projectedBy: ObservationMaskingCompactor(config: config.masking)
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
        try await compactNow(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: AgentCompactionContext()
        )
    }

    public func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext
    ) async throws -> AgentCompactionResult {
        let summaryResult = try await LLMSummaryCompactor(config: config.summary).compactNow(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: turnContext,
            projectedBy: ObservationMaskingCompactor(config: config.masking)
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
    /// Projects the latest user turns and offers search and read tools over this conversation.
    case searchableHistory(tailTurns: Int = 3)
    /// Rolling-window environment Observation Masking (`f_mask(τ, M)`).
    case observationMasking(ObservationMaskingConfig)
    /// Trajectory folding via an LLM summarizer (`LLM-Summary`) after `N + M` turns.
    case llmSummary(LLMSummaryConfig)
    /// Hybrid strategy combining immediate Observation Masking (`W`) with deferred `LLM-Summary` (`N, M`).
    case hybrid(HybridCompactionConfig)
    /// The default: sends everything until the conversation is large, then archives old tool results behind
    /// pointers the agent can read back, and summarizes within the conversation once pointers no longer suffice.
    case archive(ArchiveConfig)

    /// Convenience factory for the archive strategy with default (`tokenThreshold = 250_000, tailTurns = 3`) or
    /// custom parameters.
    public static func archive(
        tokenThreshold: Int = ArchiveConfig.defaultTokenThreshold,
        tailTurns: Int = ArchiveConfig.defaultTailTurns,
        summarizerModel: String? = nil
    ) -> AgentCompactionStrategy {
        .archive(ArchiveConfig(tokenThreshold: tokenThreshold, tailTurns: tailTurns, summarizerModel: summarizerModel))
    }

    /// Lets the model archive selected text results early. Automatic archiving and summaries
    /// still run at the configured threshold. The tail protects against automatic archiving only.
    public static func selfManaged(
        tokenThreshold: Int = ArchiveConfig.defaultTokenThreshold,
        tailTurns: Int = ArchiveConfig.defaultTailTurns,
        summarizerModel: String? = nil
    ) -> AgentCompactionStrategy {
        .archive(ArchiveConfig(
            tokenThreshold: tokenThreshold,
            tailTurns: tailTurns,
            summarizerModel: summarizerModel,
            allowsModelArchiving: true
        ))
    }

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
        preservesInitialUserMessage: Bool = true,
        tokenThreshold: Int? = nil,
        minTurnsBetweenSummaries: Int = 1,
        inConversationSummary: Bool = false
    ) -> AgentCompactionStrategy {
        .llmSummary(
            LLMSummaryConfig(
                accumulateTurns: accumulateTurns,
                tailTurns: tailTurns,
                summarizerModel: summarizerModel,
                customPrompt: customPrompt,
                preservesInitialUserMessage: preservesInitialUserMessage,
                tokenThreshold: tokenThreshold,
                minTurnsBetweenSummaries: minTurnsBetweenSummaries,
                inConversationSummary: inConversationSummary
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
        preservesInitialUserMessage: Bool = true,
        tokenThreshold: Int? = nil,
        minTurnsBetweenSummaries: Int = 1,
        inConversationSummary: Bool = false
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
                preservesInitialUserMessage: preservesInitialUserMessage,
                tokenThreshold: tokenThreshold,
                minTurnsBetweenSummaries: minTurnsBetweenSummaries,
                inConversationSummary: inConversationSummary
            )
        )
    }

    public func compact(_ messages: [ChatMessage]) -> [ChatMessage] {
        switch self {
        case .searchableHistory(let tailTurns):
            var remaining = max(1, tailTurns)
            // The notice that continues a cut-off reply is part of its turn, not the start of one.
            for index in messages.indices.reversed() where messages[index].role == "user"
                && messages[index].content != AgentContext.continuationNotice {
                remaining -= 1
                if remaining == 0 { return Array(messages[index...]) }
            }
            return messages
        case .none:
            return messages
        case .observationMasking(let config):
            return ObservationMaskingCompactor(config: config).compact(messages)
        case .llmSummary(let config):
            return LLMSummaryCompactor(config: config).compact(messages)
        case .hybrid(let config):
            return HybridCompactor(config: config).compact(messages)
        case .archive(let config):
            return ArchiveCompactor(config: config).compact(messages)
        }
    }

    public func prepareTurn(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        try await prepareTurn(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: AgentCompactionContext()
        )
    }

    public func prepareTurn(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext
    ) async throws -> AgentCompactionResult {
        switch self {
        case .none, .searchableHistory:
            return AgentCompactionResult(canonicalMessages: messages, requestMessages: compact(messages))
        case .observationMasking(let config):
            return try await ObservationMaskingCompactor(config: config).prepareTurn(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm,
                turnContext: turnContext
            )
        case .llmSummary(let config):
            return try await LLMSummaryCompactor(config: config).prepareTurn(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm,
                turnContext: turnContext
            )
        case .hybrid(let config):
            return try await HybridCompactor(config: config).prepareTurn(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm,
                turnContext: turnContext
            )
        case .archive(let config):
            return try await ArchiveCompactor(config: config).prepareTurn(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm,
                turnContext: turnContext
            )
        }
    }

    public func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient
    ) async throws -> AgentCompactionResult {
        try await compactNow(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: AgentCompactionContext()
        )
    }

    public func compactNow(
        messages: [ChatMessage],
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        turnContext: AgentCompactionContext
    ) async throws -> AgentCompactionResult {
        switch self {
        case .searchableHistory:
            return AgentCompactionResult(canonicalMessages: messages, requestMessages: compact(messages))
        case .none, .observationMasking:
            return try await compactNowWithDefaultSummarizer(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm,
                turnContext: turnContext
            )
        case .llmSummary(let config):
            return try await LLMSummaryCompactor(config: config).compactNow(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm,
                turnContext: turnContext
            )
        case .hybrid(let config):
            return try await HybridCompactor(config: config).compactNow(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm,
                turnContext: turnContext
            )
        case .archive(let config):
            return try await ArchiveCompactor(config: config).compactNow(
                messages: messages,
                model: model,
                connection: connection,
                llm: llm,
                turnContext: turnContext
            )
        }
    }
}
