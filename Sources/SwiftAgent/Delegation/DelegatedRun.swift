//
//  DelegatedRun.swift
//  SwiftAgent
//
//  What a conversation keeps of a helper's work, and the events that report
//  it while it happens.
//

import Foundation

/// A helper's work on one task: a small record the conversation keeps beside the `delegate` call's result
/// (`ContextEntry.delegation`), for people to read. It is never sent to the model.
public struct DelegatedRun: Sendable, Equatable, Codable, Identifiable {
    public enum Outcome: String, Sendable, Equatable, Codable {
        case running
        case finished
        /// It used all its rounds and then reported what it had.
        case cutShort
        case failed
    }

    public var id: String { agent.id }
    public var agent: AgentIdentity
    public var title: String
    public var canEdit: Bool
    public var outcome: Outcome
    /// How many tool calls it made.
    public var toolCalls: Int
    public var spend: Spend
    /// How long it took, formatted, once it is done.
    public var duration: String?
    /// What it reported, or why it failed.
    public var report: String?

    public init(
        agent: AgentIdentity,
        title: String,
        canEdit: Bool = false,
        outcome: Outcome = .running,
        toolCalls: Int = 0,
        spend: Spend = .zero,
        duration: String? = nil,
        report: String? = nil
    ) {
        self.agent = agent
        self.title = title
        self.canEdit = canEdit
        self.outcome = outcome
        self.toolCalls = toolCalls
        self.spend = spend
        self.duration = duration
        self.report = report
    }
}

/// Something the helpers of one `delegate` call did, reported to `AgentLoopObserver.onDelegation`. Helpers work at the
/// same time, so their events interleave; `run` is the `DelegatedRun.id` of the helper an event is about.
public enum DelegationEvent: Sendable, Equatable {
    /// The helpers are about to start, in the order of their tasks.
    case started([DelegatedRun])
    case toolStarted(run: DelegatedRun.ID, ToolCallStart)
    case toolCompleted(run: DelegatedRun.ID, ToolCallTrace)
    /// A helper finished, was cut short or failed.
    case finished(DelegatedRun)
}
