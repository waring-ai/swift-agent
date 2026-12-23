//
//  TeamWorkspace.swift
//  SwiftAgentGallery
//
//  A team of agents an app runs together: the coordinator scenario run
//  slowly through the real agent loop, every agent's conversation recorded
//  into one replay, so the workspace can follow it live or look back.
//

import Combine
import SwiftAgent
import SwiftAgentUI
import SwiftUI

/// Runs a team of agents and keeps what the workspace page shows of them.
@MainActor
final class TeamWorkspace: ObservableObject {
    // MARK: - Properties

    let scenario: MockScenario
    let replay: ConversationReplay
    @Published private(set) var isRunning = false
    @Published private(set) var failures: [ScenarioRun.Failure] = []
    /// The agent whose turn is running, while the team runs.
    @Published private(set) var workingAgentID: String?

    private let latency: Duration
    private var task: Task<Void, Never>?
    private var generation = 0
    private var forwarding: AnyCancellable?

    // MARK: - Init

    init(scenario: MockScenario = .coordinatorAndHelpers, latency: Duration = .milliseconds(1_100)) {
        self.scenario = scenario
        self.latency = latency
        replay = ConversationReplay(isLive: true)
        // The page reads the replay's position through the agents' activity, so it redraws when the replay moves.
        forwarding = replay.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    // MARK: - Running

    func startIfNeeded() {
        guard generation == 0 else { return }
        run()
    }

    /// Runs the team from the start, following it live.
    func run() {
        task?.cancel()
        generation += 1
        let current = generation
        let steps = scenario.steps
        replay.goLive()
        replay.reset()
        replay.isReceiving = true
        failures = []
        isRunning = true
        workingAgentID = steps.first?.agent.identity.id
        var finished = 0
        task = Task { [weak self, scenario, latency] in
            let store = AgentInspectorStore(capacity: 200)
            await ScenarioRunner.run(scenario, into: store, latency: latency) { run in
                guard let self, self.generation == current else { return }
                for conversation in run.conversations {
                    self.replay.record(conversation.context, for: conversation.agent)
                }
                self.failures = run.failures
                finished = min(finished + 1, steps.count)
                self.workingAgentID = finished < steps.count ? steps[finished].agent.identity.id : nil
            }
            guard let self, self.generation == current else { return }
            self.isRunning = false
            self.workingAgentID = nil
            self.replay.isReceiving = false
        }
    }

    // MARK: - Reading

    /// Every agent of the team, doing what it was doing at the replay's position.
    var agents: [AgentPresence] {
        scenario.agents.map { agent in
            AgentPresence(
                agent.identity,
                activity: activity(of: agent.identity.id),
                detail: agent.model,
                contextUsage: contextUsage(of: agent)
            )
        }
    }

    /// How full `agent`'s context was at the replay's position.
    private func contextUsage(of agent: MockAgent) -> ContextUsage? {
        let entries = replay.entries(for: agent.identity.id)
        return agent.compaction.contextUsage(of: AgentContext(id: nil, sections: agent.sections, entries: entries))
    }

    /// One line on where the team is.
    var status: String {
        if !replay.isLive {
            return "Looking back · step \(replay.position) of \(replay.steps.count)"
        }
        if isRunning { return "Working" }
        return failures.isEmpty ? "Finished" : "Finished with \(failures.count) failed"
    }

    private func activity(of id: String) -> AgentActivity {
        if !replay.isLive {
            // Looking back, the agent that took the shown step is the one at work.
            if replay.current?.agent.id == id { return .working(nil) }
            return replay.hasStarted(id) ? .idle : .notStarted
        }
        if workingAgentID == id { return .working(nil) }
        if let failure = failures.last(where: { $0.agent.id == id }) { return .failed(failure.message) }
        return replay.hasStarted(id) ? .idle : .notStarted
    }
}
