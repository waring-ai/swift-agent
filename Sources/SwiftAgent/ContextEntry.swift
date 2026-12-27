//
//  ContextEntry.swift
//  SwiftAgent
//
//  The conversation half of an `AgentContext`: every message the agent and
//  the person exchanged, kept for as long as the conversation lasts. Entries
//  have stable ids, so a client that sees the conversation over many requests
//  (such as Agent Portal's) can follow one from request to request, and
//  compaction marks entries summarized rather than removing them.
//

import Foundation

/// One message of a conversation. `turnID` and `round` say which turn added
/// it and in which of that turn's model rounds; entries from history that
/// predates them have neither.
public struct ContextEntry: Sendable, Equatable, Codable, Identifiable {
    /// What an entry is, as read from its message.
    public enum Kind: String, Sendable, Equatable, Codable {
        /// Said by the person.
        case user
        /// Said by the model, with any tool calls it made.
        case assistant
        /// A tool's answer to one of the model's calls.
        case toolResult
        /// A summary checkpoint standing in for compacted history.
        case summary
        /// A message the host placed in the conversation and described with a section.
        case update
        /// Any other role.
        case other
    }

    /// Whether the entry is still sent to the model.
    public enum State: Sendable, Equatable, Codable {
        case active
        /// Folded by compaction into the summary entry `by`; nil when a
        /// compactor dropped the entry without a summary taking its place.
        case summarized(by: String?)
    }

    public var id: String
    public var kind: Kind
    public var message: ChatMessage
    public var turnID: String?
    public var round: Int?
    /// What a host-placed message is, for updates the host describes.
    public var section: ContextSection?
    public var state: State
    /// The helpers behind a `delegate` call's result, for people to read; the model is sent only the message.
    public var delegation: [DelegatedRun]?
    /// The meter first sent with this result. Reusing it keeps subsequent request prefixes stable.
    var contextMeter: String?

    public init(
        id: String = UUID().uuidString,
        message: ChatMessage,
        turnID: String? = nil,
        round: Int? = nil,
        section: ContextSection? = nil,
        state: State = .active,
        delegation: [DelegatedRun]? = nil
    ) {
        self.id = id
        self.kind = section == nil ? Kind(message) : .update
        self.message = message
        self.turnID = turnID
        self.round = round
        self.section = section
        self.state = state
        self.delegation = delegation
    }

    public var isActive: Bool { state == .active }
}

extension ContextEntry.Kind {
    init(_ message: ChatMessage) {
        switch message.role {
        case "user": self = LLMSummaryCompactor.isCheckpoint(message) ? .summary : .user
        case "assistant": self = .assistant
        case "tool": self = .toolResult
        default: self = .other
        }
    }
}

/// Which entries a request's messages are. A request sends the system prompt
/// and then the conversation's active entries in order, as its compactor
/// projected them. `projection` holds what was sent in place of an entry the
/// projection rewrote, such as an old tool result replaced by a placeholder,
/// so the request can be read back from the context and its window (see
/// `AgentContext.messages(in:)`).
public struct ContextWindow: Sendable, Equatable, Codable {
    public struct Slot: Sendable, Equatable, Codable {
        /// Index of the message in the request, for reading; the slots' order is
        /// the request's.
        public var message: Int
        public var entryID: String
        /// Whether the request sent the entry rewritten rather than as it is.
        public var isMasked: Bool
        /// The message sent in place of the entry's, when it was rewritten.
        public var projection: ChatMessage?

        public init(message: Int, entryID: String, isMasked: Bool = false, projection: ChatMessage? = nil) {
            self.message = message
            self.entryID = entryID
            self.isMasked = isMasked || projection != nil
            self.projection = projection
        }
    }

    public var slots: [Slot]

    public init(slots: [Slot] = []) {
        self.slots = slots
    }
}
