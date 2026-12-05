//
//  ScenarioSession.swift
//  SwiftAgentGallery
//
//  One scenario's runs. Each run records into a fresh store, so a replay
//  never mixes with the run before it, and a run that is replaced stops
//  reporting.
//

import SwiftAgentUI
import SwiftUI

/// Runs one scenario and keeps what its latest run produced.
@MainActor
final class ScenarioSession: ObservableObject {
    // MARK: - Nested types

    /// How the detail view shows a run.
    enum Mode: String, CaseIterable, Identifiable {
        /// One agent's conversation as SwiftAgentUI's chat views show it to a person.
        case chat = "Chat"
        /// The inspector over one agent's final conversation and its requests.
        case inspector = "Inspector"
        /// The live inspector following the store as requests are recorded.
        case live = "Live"

        var id: Self { self }
    }

    // MARK: - Properties

    /// How long each scripted request takes when replaying.
    static let replayLatency: Duration = .milliseconds(700)

    let scenario: MockScenario
    @Published private(set) var store = AgentInspectorStore(capacity: 1_000)
    @Published private(set) var run = ScenarioRun()
    @Published private(set) var isRunning = false
    /// Counts runs, so views showing a run can reset when a new one starts.
    @Published private(set) var generation = 0

    private var task: Task<Void, Never>?

    // MARK: - Init

    init(scenario: MockScenario) {
        self.scenario = scenario
    }

    // MARK: - Running

    /// Runs the scenario unless it has run already or is running.
    func startIfNeeded() {
        guard generation == 0 else { return }
        start()
    }

    /// Runs the scenario from the start, replacing the previous run. `latency` slows each request down.
    func start(latency: Duration = .zero) {
        task?.cancel()
        generation += 1
        let current = generation
        let store = AgentInspectorStore(capacity: 1_000)
        self.store = store
        run = ScenarioRun()
        isRunning = true
        task = Task { [weak self, scenario] in
            await ScenarioRunner.run(scenario, into: store, latency: latency) { progress in
                guard let self, self.generation == current else { return }
                self.run = progress
            }
            guard let self, self.generation == current else { return }
            self.isRunning = false
        }
    }

    // MARK: - Reading

    /// What the run has cost so far, as the scripted endpoint reported it.
    var totalCost: Double {
        store.exchanges.compactMap { $0.response?.usage?.cost }.reduce(0, +)
    }
}
