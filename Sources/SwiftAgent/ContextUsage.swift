//
//  ContextUsage.swift
//  SwiftAgent
//
//  How full an agent's context is, counted towards its next compaction. Each
//  strategy compacts on its own trigger, so each measures itself against that
//  trigger, and what a UI shows can't drift from when compaction happens.
//

import Foundation

/// How far a conversation has grown towards the point where its strategy next compacts it.
public struct ContextUsage: Sendable, Equatable, Codable {
    /// What the strategy's trigger counts.
    public enum Unit: String, Sendable, Codable {
        /// Tokens, as the provider reported them or estimated at four UTF-8 bytes each.
        case tokens
        /// Rounds of tool calls since the last summary.
        case toolRounds
    }

    /// How much has accumulated. It passes `limit` when compaction is due but has to wait, such as for enough
    /// tool-calling rounds to fold.
    public var used: Int
    /// How much sets off the next compaction.
    public var limit: Int
    public var unit: Unit

    public init(used: Int, limit: Int, unit: Unit) {
        self.used = max(0, used)
        self.limit = max(1, limit)
        self.unit = unit
    }

    /// `used` as a share of `limit`, from 0 to 1.
    public var fraction: Double { min(Double(used) / Double(limit), 1) }

    /// `fraction` as a whole percentage, rounded down so that 100 always means compaction is due.
    public var percent: Int { Int(fraction * 100) }

    /// Whether the next request is due to compact.
    public var isFull: Bool { used >= limit }
}

// MARK: - Measuring

public extension AgentContextCompactor {
    /// How full `context` is with no request reported to go by, such as a restored conversation.
    func contextUsage(of context: AgentContext) -> ContextUsage? {
        contextUsage(of: context, lastPromptTokens: nil)
    }

    func contextUsage(of context: AgentContext, lastPromptTokens: Int?) -> ContextUsage? {
        nil
    }
}

public extension ArchiveCompactor {
    /// The messages as the next request sends them, against the threshold. Results already archived count as their
    /// pointers. The prompt and tools don't count, as they don't towards the threshold.
    func contextUsage(of context: AgentContext, lastPromptTokens: Int?) -> ContextUsage? {
        ContextUsage(
            used: Self.estimatedTokens(in: compact(context.history)),
            limit: config.tokenThreshold,
            unit: .tokens
        )
    }
}

public extension LLMSummaryCompactor {
    /// Tool-calling rounds since the last summary, or prompt tokens when there is a `tokenThreshold` and they are
    /// nearer to theirs.
    func contextUsage(of context: AgentContext, lastPromptTokens: Int?) -> ContextUsage? {
        contextUsage(of: context, sending: context.history, lastPromptTokens: lastPromptTokens)
    }

    /// `contextUsage` for a strategy that sends the history rewritten as `messages`.
    internal func contextUsage(
        of context: AgentContext,
        sending messages: [ChatMessage],
        lastPromptTokens: Int?
    ) -> ContextUsage? {
        let rounds = ContextUsage(
            used: Self.toolRoundStarts(in: context.history).count,
            limit: config.accumulateTurns + config.tailTurns,
            unit: .toolRounds
        )
        guard let tokenThreshold = config.tokenThreshold else { return rounds }
        let estimate = ArchiveCompactor.estimatedTokens(
            in: [ChatMessage(role: "system", content: context.render())] + messages
        )
        let tokens = ContextUsage(used: lastPromptTokens ?? estimate, limit: tokenThreshold, unit: .tokens)
        return tokens.fraction >= rounds.fraction ? tokens : rounds
    }
}

public extension HybridCompactor {
    /// As its summary measures it. Masking runs all the time, so it isn't what the context fills up towards.
    func contextUsage(of context: AgentContext, lastPromptTokens: Int?) -> ContextUsage? {
        LLMSummaryCompactor(config: config.summary).contextUsage(
            of: context,
            sending: compact(context.history),
            lastPromptTokens: lastPromptTokens
        )
    }
}

public extension AgentCompactionStrategy {
    /// Nil for the strategies with no point to fill up towards: `none` never compacts, and `searchableHistory` and
    /// `observationMasking` move their window along as the conversation goes.
    func contextUsage(of context: AgentContext, lastPromptTokens: Int?) -> ContextUsage? {
        switch self {
        case .none, .searchableHistory, .observationMasking:
            return nil
        case .llmSummary(let config):
            return LLMSummaryCompactor(config: config).contextUsage(of: context, lastPromptTokens: lastPromptTokens)
        case .hybrid(let config):
            return HybridCompactor(config: config).contextUsage(of: context, lastPromptTokens: lastPromptTokens)
        case .archive(let config):
            return ArchiveCompactor(config: config).contextUsage(of: context, lastPromptTokens: lastPromptTokens)
        }
    }
}
