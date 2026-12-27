//
//  ArchiveCompaction.swift
//  SwiftAgent
//
//  The default compaction strategy. It sends the whole conversation until it is
//  large, then archives old tool results in one batch and leaves a pointer to each,
//  which the agent can read back with the history tools. When pointers alone no
//  longer keep the conversation under the threshold, an in-conversation summary
//  folds older history, keeping the pointers' call IDs. Nothing is deleted: the
//  archived originals stay in the conversation's entries.
//

import Foundation

/// Configuration for the archive strategy (`AgentCompactionStrategy.archive`).
public struct ArchiveConfig: Codable, Sendable, Equatable {
    /// Estimated conversation tokens at which old tool results are archived, and the size the conversation must stay
    /// under once they are, before older history is summarized. Estimated at four UTF-8 bytes a token over the
    /// messages only: the system prompt and tool definitions don't count.
    public var tokenThreshold: Int
    /// Latest tool-calling rounds whose results always stay whole, and that a summary leaves unfolded.
    public var tailTurns: Int
    /// Optional model for summaries. When `nil`, the turn's own model summarizes within the conversation, so the
    /// provider serves the folded history from its prompt cache.
    public var summarizerModel: String?
    /// Whether the model can also archive completed text results before the automatic threshold.
    public var allowsModelArchiving: Bool

    public static let defaultTokenThreshold = 250_000
    public static let defaultTailTurns = 3

    public init(
        tokenThreshold: Int = Self.defaultTokenThreshold,
        tailTurns: Int = Self.defaultTailTurns,
        summarizerModel: String? = nil,
        allowsModelArchiving: Bool = false
    ) {
        self.tokenThreshold = max(1, tokenThreshold)
        self.tailTurns = max(1, tailTurns)
        self.summarizerModel = summarizerModel
        self.allowsModelArchiving = allowsModelArchiving
    }

    private enum CodingKeys: String, CodingKey {
        case tokenThreshold, tailTurns, summarizerModel, allowsModelArchiving
    }

    /// Fields left out decode as their defaults.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            tokenThreshold: try container.decodeIfPresent(Int.self, forKey: .tokenThreshold) ?? Self.defaultTokenThreshold,
            tailTurns: try container.decodeIfPresent(Int.self, forKey: .tailTurns) ?? Self.defaultTailTurns,
            summarizerModel: try container.decodeIfPresent(String.self, forKey: .summarizerModel),
            allowsModelArchiving: try container.decodeIfPresent(Bool.self, forKey: .allowsModelArchiving) ?? false
        )
    }
}

/// Concrete compactor for the archive strategy.
///
/// Which results are archived is worked out from the messages alone, replaying the decision at every point where a
/// request was sent. A decision therefore never changes once made, so every later request repeats the same pointers
/// and the provider's prompt cache keeps matching until the next batch.
public struct ArchiveCompactor: AgentContextCompactor, Codable, Sendable, Equatable {
    /// Added to the system prompt once something is archived or summarized. Without it, agents trusted their notes
    /// and answered without looking.
    public static let guidance = """
    Earlier history has been archived or summarized, and the originals are kept. Archived tool results show as \
    [Archived …] with their call ID. Your notes and summaries can miss details: before relying on an earlier \
    detail, read it back with read_context_history or find it with search_context_history.
    """

    /// The system prompt section that carries `guidance`.
    public static let guidanceSection = ContextSection(
        id: "archive",
        kind: .instructions,
        title: "Archived history",
        stability: .session,
        text: guidance
    )

    static let pointerPrefix = "[Archived "
    private static let bytesPerToken = 4
    private static let previewLength = 160

    /// Added to the summarizer's instructions, so a summary says where archived details can be read back.
    static let summaryPrompt = LLMSummaryCompactor.defaultSummarizerSystemPrompt + """


    Some tool results appear as [Archived …] pointers with a call ID; their full text is kept. For any that still \
    matter, keep the call ID beside what it holds, so the detail can be read back.
    """

    public var config: ArchiveConfig

    public init(config: ArchiveConfig = ArchiveConfig()) {
        self.config = config
    }

    // MARK: - AgentContextCompactor

    public func compact(_ messages: [ChatMessage]) -> [ChatMessage] {
        let archived = archivedIndices(in: messages)
        guard !archived.isEmpty else { return messages }
        return messages.indices.map { archived.contains($0) ? Self.pointer(to: messages[$0]) : messages[$0] }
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
        let projected = compact(messages)
        guard Self.estimatedTokens(in: projected) >= config.tokenThreshold else {
            return AgentCompactionResult(canonicalMessages: messages, requestMessages: projected)
        }
        // Archiving no longer keeps the conversation small enough, so older history is folded, all but the tail.
        let folded = try await summarizer.prepareTurn(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: turnContext,
            projectedBy: self
        )
        return AgentCompactionResult(
            canonicalMessages: folded.canonicalMessages,
            requestMessages: compact(folded.canonicalMessages),
            spend: folded.spend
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
        let folded = try await summarizer.compactNow(
            messages: messages,
            model: model,
            connection: connection,
            llm: llm,
            turnContext: turnContext,
            projectedBy: self
        )
        return AgentCompactionResult(
            canonicalMessages: folded.canonicalMessages,
            requestMessages: compact(folded.canonicalMessages),
            spend: folded.spend
        )
    }

    // MARK: - Pointers

    /// Whether `message` is a pointer standing in for an archived result.
    public static func isPointer(_ message: ChatMessage) -> Bool {
        message.role == "tool" && message.content?.hasPrefix(pointerPrefix) == true
    }

    /// The pointer sent in place of the tool result `message`.
    static func pointer(to message: ChatMessage) -> ChatMessage {
        let text = message.content ?? ""
        let id = message.tool_call_id ?? ""
        var archived = message
        archived.parts = [.text(
            "\(pointerPrefix)\(message.name ?? "tool") result, call \(id), \(text.count) characters. "
                + "Read it with read_context_history {\"id\": \"\(id)\"}. "
                + "It starts: \(AgentLoop.summarize(String(text.prefix(previewLength * 4)), limit: previewLength))]"
        )]
        return archived
    }

    // MARK: - Archiving

    /// Fold all but the tail when the threshold is still exceeded, within the conversation where possible.
    private var summarizer: LLMSummaryCompactor {
        LLMSummaryCompactor(config: LLMSummaryConfig(
            accumulateTurns: 1,
            tailTurns: config.tailTurns,
            summarizerModel: config.summarizerModel,
            customPrompt: Self.summaryPrompt,
            inConversationSummary: true
        ))
    }

    /// The indices of the tool results `messages` sends as pointers. The decision is replayed at each point a
    /// request was sent, which is wherever the model answered next and at the end, so it only ever depends on the
    /// conversation up to that point.
    func archivedIndices(in messages: [ChatMessage]) -> Set<Int> {
        let limit = config.tokenThreshold * Self.bytesPerToken
        var archived: Set<Int> = []
        var savings: [Int: Int?] = [:]
        var size = 0
        var rounds: [Int] = []
        var lastNote: Int?
        var results: [String: Int] = [:]
        for index in messages.indices {
            let message = messages[index]
            size += Self.bytes(in: message)
            // Apply successful selections at the point they were made. Applying them at the start
            // could undo an earlier automatic batch and invalidate a cached prefix.
            if config.allowsModelArchiving, message.role == "tool" {
                for id in ContextArchiveTool.selections(in: message) {
                    guard let target = results[id], !archived.contains(target),
                          let saving = ContextArchiveTool.saving(for: messages[target]) else { continue }
                    archived.insert(target)
                    size -= saving
                }
                if let id = message.tool_call_id { results[id] = index }
            }
            if message.role == "assistant" {
                if message.tool_calls?.isEmpty == false {
                    rounds.append(index)
                }
                if message.content?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                    lastNote = index
                }
            }
            let isRequest = index == messages.count - 1 || messages[index + 1].role == "assistant"
            guard isRequest, size >= limit else { continue }

            let tailStart = rounds.count > config.tailTurns ? rounds[rounds.count - config.tailTurns] : 0
            // A result archived before the agent has written about it leaves a gap it doesn't know to look for, so
            // results wait for a later reply until the conversation is half as large again as the threshold.
            let isOverLimit = size * 2 >= limit * 3
            let end = isOverLimit ? tailStart : min(tailStart, lastNote ?? 0)
            var freed = 0
            var candidates: [Int] = []
            for candidate in 0..<end where !archived.contains(candidate) {
                if savings[candidate] == nil {
                    savings[candidate] = Self.saving(archiving: messages[candidate])
                }
                guard let saving = savings[candidate] ?? nil else { continue }
                freed += saving
                candidates.append(candidate)
            }
            // Rewriting earlier messages costs the prompt cache, so a batch has to free at least half.
            guard freed * 2 >= size else { continue }
            archived.formUnion(candidates)
            size -= freed
        }
        return archived
    }

    /// Bytes a pointer saves over `message`, or nil when it isn't a tool result worth archiving. Results with images
    /// or files stay, since the history tools read back text only.
    static func saving(archiving message: ChatMessage) -> Int? {
        guard message.role == "tool", message.attachments.isEmpty, let text = message.content else { return nil }
        let saving = text.utf8.count - (pointer(to: message).content?.utf8.count ?? 0)
        return saving > 0 ? saving : nil
    }

    private static func bytes(in message: ChatMessage) -> Int {
        (message.content?.utf8.count ?? 0) + (message.tool_calls ?? []).reduce(0) { $0 + $1.function.arguments.utf8.count }
    }

    static func estimatedTokens(in messages: [ChatMessage]) -> Int {
        messages.reduce(0) { $0 + bytes(in: $1) } / bytesPerToken
    }
}
