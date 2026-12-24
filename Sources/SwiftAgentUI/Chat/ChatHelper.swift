//
//  ChatHelper.swift
//  SwiftAgentUI
//
//  A helper an agent delegated a task to, as a chat shows it: what it was
//  asked, what it is doing or did, and what it reported.
//

import SwiftAgent

/// One helper of a `delegate` call.
public struct ChatHelper: Sendable, Equatable, Identifiable {
    // MARK: - Properties

    public var run: DelegatedRun
    /// Its tool calls, known only while the turn it helps runs; a saved conversation keeps only their number.
    public var steps: [ChatToolStep]

    public var id: DelegatedRun.ID { run.id }

    // MARK: - Init

    public init(run: DelegatedRun, steps: [ChatToolStep] = []) {
        self.run = run
        self.steps = steps
    }

    // MARK: - Reading

    public var isRunning: Bool { run.outcome == .running }

    public var toolCount: Int { max(run.toolCalls, steps.count) }

    /// The tool call it is making now.
    public var currentStep: ChatToolStep? {
        isRunning ? steps.last { $0.state == .running } : nil
    }

    var state: ChatToolStep.State {
        switch run.outcome {
        case .running: return .running
        case .finished, .cutShort: return .succeeded
        case .failed: return .failed
        }
    }
}

// MARK: - Following a delegation

extension ChatToolStep {
    /// Takes on what the helpers of this `delegate` call did.
    mutating func apply(_ event: DelegationEvent) {
        switch event {
        case .started(let runs):
            helpers = runs.map { ChatHelper(run: $0) }
        case .toolStarted(let run, let start):
            update(run) { $0.steps.append(ChatToolStep(start)) }
        case .toolCompleted(let run, let trace):
            update(run) { helper in
                guard let index = helper.steps.firstIndex(where: { $0.id == trace.id.uuidString }) else { return }
                helper.steps[index].finish(with: trace)
            }
        case .finished(let run):
            update(run.id) { $0.run = run }
        }
    }

    private mutating func update(_ id: ChatHelper.ID, _ change: (inout ChatHelper) -> Void) {
        guard let index = helpers.firstIndex(where: { $0.id == id }) else { return }
        change(&helpers[index])
    }
}
