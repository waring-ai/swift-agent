//
//  DelegationRunner.swift
//  SwiftAgent
//
//  Answers a turn's `delegate` calls: runs each task's helper through the
//  agent loop, all at once, and joins their reports into the call's result.
//

import Foundation

/// Runs helpers with what the turn they belong to runs with.
struct DelegationRunner: Sendable {
    // MARK: - Nested types

    struct Outcome: Sendable {
        var result: AgentToolResult
        var runs: [DelegatedRun]
    }

    /// What a helper has done so far, which outlives a turn that throws.
    private actor Progress {
        private(set) var toolCalls = 0
        private(set) var spend = Spend.zero
        private(set) var context: AgentContext?
        /// Why the host said the budget is spent, when it did.
        private(set) var budgetReason: String?

        func toolStarted() { toolCalls += 1 }
        func add(_ delta: Spend) { spend += delta }
        func update(_ context: AgentContext) { self.context = context }
        func budgetSpent(_ reason: String?) { budgetReason = budgetReason ?? reason }
    }

    // MARK: - Properties

    static let wrapUpPrompt = """
        You have used all your rounds. Don't call any more tools. Reply now with your report: what you found or \
        changed so far, and what is unfinished.
        """

    let delegation: AgentDelegation
    let model: String
    let temperature: Double
    let maxConcurrentToolCalls: Int
    let compaction: any AgentContextCompactor
    let connection: LLMSnapshot
    let llm: any AgentLLMClient
    let retryPolicy: LLMRetryPolicy
    let provider: any AgentToolProvider
    let observer: AgentLoopObserver
    let agent: AgentIdentity?

    // MARK: - Running

    /// Runs the tasks of `call` and returns every helper's report once all are done. A helper that fails says so in its
    /// report and doesn't stop the others; only cancellation and a spent budget are thrown, which end the turn.
    func run(_ call: ToolCallStart) async throws -> Outcome {
        let tasks: [DelegatedTask]
        do {
            tasks = try DelegatedTask.tasks(in: call.arguments, limit: delegation.maxTasks)
        } catch {
            return Outcome(result: "ERROR: \(error)", runs: [])
        }

        var runs = tasks.enumerated().map { index, task in
            DelegatedRun(agent: identity(number: index + 1), title: task.title, canEdit: task.canEdit)
        }
        await observer.onDelegation?(call.id, .started(runs))
        try await withThrowingTaskGroup(of: (Int, DelegatedRun).self) { group in
            for (index, task) in tasks.enumerated() {
                let run = runs[index]
                group.addTask { (index, try await help(with: task, as: run, for: call.id)) }
            }
            for try await (index, run) in group {
                runs[index] = run
            }
        }
        return Outcome(result: AgentToolResult(text: Self.report(on: runs)), runs: runs)
    }

    // MARK: - One helper

    private func help(with task: DelegatedTask, as run: DelegatedRun, for callID: UUID) async throws -> DelegatedRun {
        let clock = ContinuousClock()
        let start = clock.now
        let progress = Progress()
        let provider = HelperToolProvider(
            base: await delegation.helperProvider?(task, self.provider) ?? self.provider,
            canEdit: task.canEdit,
            maxRounds: delegation.maxRounds,
            guidance: delegation.helperGuidance
        )
        let observer = observer(of: run.id, for: callID, progress: progress)

        var run = run
        var conversation: AgentContext?
        do {
            let (result, wasCutShort) = try await turn(
                on: task,
                as: run.agent,
                provider: provider,
                observer: observer,
                progress: progress
            )
            conversation = result.context
            run.outcome = wasCutShort ? .cutShort : .finished
            run.report = result.reply.isEmpty ? "The helper finished without a report." : result.reply
        } catch {
            if Task.isCancelled || error is CancellationError { throw AgentLoopError.cancelled }
            if let reason = await progress.budgetReason { throw AgentLoopError.budgetExceeded(reason) }
            run.outcome = .failed
            run.report = (error as? any LocalizedError)?.errorDescription ?? String(describing: error)
        }
        run.toolCalls = await progress.toolCalls
        run.spend = await progress.spend
        run.duration = AgentLoop.formatDuration(start.duration(to: clock.now))

        if let onTranscript = delegation.onTranscript {
            let latest = await progress.context
            await onTranscript(run, conversation ?? latest ?? AgentContext())
        }
        await self.observer.onDelegation?(callID, .finished(run))
        return run
    }

    /// The helper's turn, and when it runs out of rounds a short one more that asks for what it has.
    private func turn(
        on task: DelegatedTask,
        as agent: AgentIdentity,
        provider: HelperToolProvider,
        observer: AgentLoopObserver,
        progress: Progress
    ) async throws -> (result: AgentTurnResult, wasCutShort: Bool) {
        do {
            let result = try await turn(
                AgentContext(),
                prompt: task.instructions,
                maxRounds: delegation.maxRounds,
                as: agent,
                provider: provider,
                observer: observer
            )
            return (result, false)
        } catch AgentLoopError.budgetExceeded(let reason) {
            // The loop throws the same error for a spent budget, which leaves nothing to pay for a report with.
            guard await progress.budgetReason == nil, let context = await progress.context else {
                throw AgentLoopError.budgetExceeded(reason)
            }
            var provider = provider
            provider.isOutOfRounds = true
            // A second round lets a helper that calls a tool anyway be refused and still report.
            let result = try await turn(
                context,
                prompt: Self.wrapUpPrompt,
                maxRounds: 2,
                as: agent,
                provider: provider,
                observer: observer
            )
            return (result, true)
        }
    }

    private func turn(
        _ context: AgentContext,
        prompt: String,
        maxRounds: Int,
        as agent: AgentIdentity,
        provider: HelperToolProvider,
        observer: AgentLoopObserver
    ) async throws -> AgentTurnResult {
        try await AgentLoop.runConversationalTurn(
            context: context,
            userPrompt: prompt,
            model: delegation.model ?? model,
            temperature: temperature,
            maxIterations: maxRounds,
            maxConcurrentToolCalls: maxConcurrentToolCalls,
            compaction: delegation.compaction ?? compaction,
            connection: connection,
            llm: llm,
            retryPolicy: retryPolicy,
            provider: provider,
            observer: observer,
            agent: agent
        )
    }

    // MARK: - Helpers

    /// Passes a helper's spend and tool calls on to the turn's observer, and keeps its progress.
    private func observer(of run: DelegatedRun.ID, for callID: UUID, progress: Progress) -> AgentLoopObserver {
        let parent = observer
        return AgentLoopObserver(
            checkBudget: {
                let reason = await parent.checkBudget?()
                await progress.budgetSpent(reason)
                return reason
            },
            onSpend: { delta in
                await progress.add(delta)
                let reason = await parent.onSpend?(delta)
                await progress.budgetSpent(reason)
                return reason
            },
            onToolCallComplete: { trace in
                await parent.onDelegation?(callID, .toolCompleted(run: run, trace))
            },
            onToolCallStarted: { start in
                await progress.toolStarted()
                await parent.onDelegation?(callID, .toolStarted(run: run, start))
            },
            onContextUpdate: { context in
                await progress.update(context)
            }
        )
    }

    /// Numbered rather than named for the task, so a client that follows agents by id sees the same few helpers.
    private func identity(number: Int) -> AgentIdentity {
        guard let agent else {
            return AgentIdentity(id: "helper-\(number)", name: "Helper \(number)")
        }
        return AgentIdentity(
            id: "\(agent.id).helper-\(number)",
            name: "\(agent.name) Helper \(number)",
            parentID: agent.id
        )
    }

    private static func report(on runs: [DelegatedRun]) -> String {
        let reports = runs.enumerated().map { index, run in
            let report = run.report ?? ""
            let body: String
            switch run.outcome {
            case .running, .finished:
                body = report
            case .cutShort:
                body = "(The helper ran out of rounds; this is what it had.)\n" + report
            case .failed:
                let warning = run.canEdit && run.toolCalls > 0
                    ? " It may have changed things first; check them before going on." : ""
                body = "The helper failed: \(report)\(warning)"
            }
            return "## \(index + 1). \(run.title)\n\(body)"
        }.joined(separator: "\n\n")
        return runs.allSatisfy { $0.outcome == .failed } ? "ERROR: No helper finished.\n\n" + reports : reports
    }
}
