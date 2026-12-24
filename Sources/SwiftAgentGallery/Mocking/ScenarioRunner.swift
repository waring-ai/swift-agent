//
//  ScenarioRunner.swift
//  SwiftAgentGallery
//
//  Runs a scenario's steps through `AgentLoop` against a scripted model,
//  recording every request into an inspector store. The conversations and
//  requests the gallery shows are the loop's own, not hand-built copies.
//

import SwiftAgent
import SwiftAgentUI

/// Runs scenarios.
@MainActor
enum ScenarioRunner {
    /// The connection every scripted request claims to use. Nothing is sent over it.
    static let connection = LLMSnapshot(baseURL: "https://mock.invalid/v1", apiKey: "")

    /// Runs `scenario` from the start, recording its requests into `store` and reporting the run after each step.
    @discardableResult
    static func run(
        _ scenario: MockScenario,
        into store: AgentInspectorStore,
        latency: Duration = .zero,
        onProgress: (ScenarioRun) -> Void = { _ in }
    ) async -> ScenarioRun {
        let client = ScriptedLLMClient(latency: latency)
        let recording = store.recording(client)
        var run = ScenarioRun()

        for (index, step) in scenario.steps.enumerated() {
            guard !Task.isCancelled else { break }
            let agent = step.agent
            var context = run.context(for: agent.identity)
            switch step {
            case .turn(_, let content, let replies):
                await client.load(replies, helpers: agent.helperReplies)
                do {
                    let result = try await AgentLoop.runConversationalTurn(
                        context: context,
                        userContent: content,
                        model: agent.model,
                        maxConcurrentToolCalls: agent.maxConcurrentToolCalls,
                        compaction: agent.compaction,
                        connection: connection,
                        llm: recording,
                        provider: agent.provider,
                        delegation: agent.delegation,
                        agent: agent.identity
                    )
                    context = result.context
                } catch {
                    run.failures.append(
                        ScenarioRun.Failure(step: index, agent: agent.identity, message: String(describing: error))
                    )
                }
            case .update(_, let message, let section):
                context.append(ChatMessage(role: "user", content: message), section: section)
            }
            run.setContext(context, for: agent.identity)
            onProgress(run)
        }
        run.isFinished = !Task.isCancelled
        onProgress(run)
        return run
    }
}
