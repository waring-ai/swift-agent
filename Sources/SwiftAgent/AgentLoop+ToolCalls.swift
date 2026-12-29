//
//  AgentLoop+ToolCalls.swift
//  SwiftAgent
//
//  Runs one round's tool calls: one at a time, or consecutive read-only calls
//  concurrently, with results kept in the order the model made the calls.
//

import Foundation

extension AgentLoop {
    /// What a round's tool calls are run against.
    struct ToolRound: Sendable {
        var provider: any AgentToolProvider
        /// The tools the round offered; a call to anything else is refused.
        var allowedNames: Set<String>
        /// The offered tools that may run alongside each other.
        var readOnlyNames: Set<String>
        var skills: [AgentSkill]
        var skillTool: AgentSkillTool
        /// The skills whose instructions the conversation the model was sent already holds; loading one again
        /// returns a pointer to that copy instead of the whole text.
        var loadedSkillIDs: Set<String>
        var history: ContextHistoryTools?
        /// Only results visible before this batch may be selected.
        var archiveCandidates: [ChatMessage]?
        /// Answers `delegate` calls; nil when the turn doesn't offer the tool.
        var delegation: DelegationRunner?
        var observer: AgentLoopObserver

        init(
            provider: any AgentToolProvider,
            tools: [AgentToolDefinition],
            skills: [AgentSkill],
            skillTool: AgentSkillTool,
            history: ContextHistoryTools? = nil,
            archiveCandidates: [ChatMessage]? = nil,
            loadedSkillIDs: Set<String> = [],
            delegation: DelegationRunner? = nil,
            observer: AgentLoopObserver
        ) {
            self.history = history
            self.archiveCandidates = archiveCandidates
            self.provider = provider
            self.allowedNames = Set(tools.map(\.name))
            var readOnlyNames = Set(tools.filter(\.isReadOnly).map(\.name))
            // The loop answers `load_skill` itself from the skills it was given, which changes nothing.
            if !skills.isEmpty {
                readOnlyNames.insert(AgentSkill.loadToolName)
            }
            self.readOnlyNames = readOnlyNames
            self.skills = skills
            self.skillTool = skillTool
            self.loadedSkillIDs = loadedSkillIDs
            self.delegation = delegation
            self.observer = observer
        }
    }

    /// What one tool call returned.
    struct ToolCallOutcome: Sendable {
        var result: AgentToolResult
        var trace: ToolCallTrace
        /// Whether the provider reported the tool gone, so it is withdrawn for the rest of the turn.
        var withdrawsTool: Bool
        /// The helpers a `delegate` call ran.
        var delegation: [DelegatedRun] = []
    }

    /// A tool call with its arguments read, ready to start.
    struct PendingToolCall: Sendable {
        var start: ToolCallStart
        /// The arguments weren't valid JSON, so the call is answered with an error instead of run.
        var isMalformed: Bool

        init(_ call: ToolCall) {
            // Some providers send "" for a call with no arguments; anything
            // else that fails to parse is reported back rather than run.
            let rawArguments = call.function.arguments
            let parsed = rawArguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? .object([:])
                : JSONValue.parse(rawArguments)
            start = ToolCallStart(callID: call.id, name: call.function.name, arguments: parsed ?? .string(rawArguments))
            isMalformed = parsed == nil
        }
    }

    /// Runs a round's tool calls and adds what each returned to `outcomes`, in the order of `calls`. When the turn is
    /// cancelled partway, `outcomes` holds those of the batches that finished.
    ///
    /// With `maxConcurrent` at 1 the calls run one after another. Above 1, each run of consecutive read-only calls
    /// runs with up to `maxConcurrent` in flight; any other call waits for the calls before it and runs alone. A tool
    /// the provider reports gone is added to `withdrawn` once the calls running beside it have finished.
    static func runToolCalls(
        _ calls: [ToolCall],
        in round: ToolRound,
        withdrawn: inout Set<String>,
        maxConcurrent: Int,
        into outcomes: inout [ToolCallOutcome]
    ) async throws {
        for batch in batches(of: calls, readOnlyNames: round.readOnlyNames, maxConcurrent: maxConcurrent) {
            if Task.isCancelled { throw AgentLoopError.cancelled }
            let pending = calls[batch].map(PendingToolCall.init)
            let batchOutcomes = try await runBatch(pending, in: round, withdrawn: withdrawn, maxConcurrent: maxConcurrent)
            for (call, outcome) in zip(pending, batchOutcomes) where outcome.withdrawsTool {
                withdrawn.insert(call.start.name)
            }
            outcomes.append(contentsOf: batchOutcomes)
        }
    }

    /// Splits `calls` into the groups that may run together: each run of consecutive read-only calls, and every
    /// other call on its own. With `maxConcurrent` at 1 or below, every call is its own group.
    static func batches(of calls: [ToolCall], readOnlyNames: Set<String>, maxConcurrent: Int) -> [Range<Int>] {
        var batches: [Range<Int>] = []
        var start = calls.startIndex
        while start < calls.endIndex {
            var end = start + 1
            if maxConcurrent > 1, readOnlyNames.contains(calls[start].function.name) {
                while end < calls.endIndex, readOnlyNames.contains(calls[end].function.name) {
                    end += 1
                }
            }
            batches.append(start..<end)
            start = end
        }
        return batches
    }

    // MARK: - Private Helpers

    /// Runs `pending` with up to `maxConcurrent` in flight, starting them in order, and returns their outcomes in
    /// that order.
    private static func runBatch(
        _ pending: [PendingToolCall],
        in round: ToolRound,
        withdrawn: Set<String>,
        maxConcurrent: Int
    ) async throws -> [ToolCallOutcome] {
        if pending.count == 1 {
            await reportStart(pending[0].start, to: round.observer)
            return [try await runToolCall(pending[0], in: round, withdrawn: withdrawn)]
        }

        var outcomes = [ToolCallOutcome?](repeating: nil, count: pending.count)
        try await withThrowingTaskGroup(of: (Int, ToolCallOutcome).self) { group in
            for (index, call) in pending.enumerated() {
                if index >= maxConcurrent, let finished = try await group.next() {
                    outcomes[finished.0] = finished.1
                }
                if Task.isCancelled { throw AgentLoopError.cancelled }
                await reportStart(call.start, to: round.observer)
                group.addTask {
                    (index, try await runToolCall(call, in: round, withdrawn: withdrawn))
                }
            }
            for try await (finished, outcome) in group {
                outcomes[finished] = outcome
            }
        }
        return outcomes.compactMap { $0 }
    }

    private static func reportStart(_ start: ToolCallStart, to observer: AgentLoopObserver) async {
        await observer.onToolCallStart?(start.name, start.arguments)
        await observer.onToolCallStarted?(start)
    }

    /// Runs one call and reports its trace. Failures become `ERROR:` results the model can read; only cancellation
    /// and a budget that helpers spent are thrown.
    private static func runToolCall(
        _ pending: PendingToolCall,
        in round: ToolRound,
        withdrawn: Set<String>
    ) async throws -> ToolCallOutcome {
        let clock = ContinuousClock()
        let callStart = clock.now
        let name = pending.start.name
        let arguments = pending.start.arguments
        var withdrawsTool = false
        var delegation: [DelegatedRun] = []

        let result: AgentToolResult
        if pending.isMalformed {
            result = AgentToolResult(text: "ERROR: Arguments for '\(name)' were not valid JSON, so the tool was not run. "
                + "Retry with a JSON object matching its parameters. Received: "
                + summarize(arguments.stringValue ?? arguments.displayText, limit: 200))
        } else if name == AgentSkill.loadToolName, !round.skills.isEmpty {
            do {
                result = AgentToolResult(text: try await round.skillTool.call(
                    name: name,
                    arguments: arguments,
                    alreadyLoaded: round.loadedSkillIDs
                ))
            } catch {
                if error is CancellationError { throw error }
                result = "ERROR: \(error)"
            }
        } else if name == ContextArchiveTool.name, let candidates = round.archiveCandidates {
            result = AgentToolResult(text: ContextArchiveTool.call(arguments, in: candidates))
        } else if let history = round.history, ContextHistoryTools.names.contains(name) {
            result = AgentToolResult(text: history.call(name, arguments: arguments))
        } else if name == AgentDelegation.toolName, let runner = round.delegation {
            let outcome = try await runner.run(pending.start)
            result = outcome.result
            delegation = outcome.runs
        } else if withdrawn.contains(name) {
            result = "ERROR: \(AgentToolUnavailableError(name: name)) It has been removed from your tools."
        } else if round.allowedNames.contains(name) {
            do {
                result = try await round.provider.executeResult(name: name, arguments: arguments)
            } catch let error as AgentToolUnavailableError {
                withdrawsTool = true
                result = "ERROR: \(error) It has been removed from your tools."
            } catch {
                if error is CancellationError { throw error }
                result = "ERROR: \(error)"
            }
        } else {
            result = "ERROR: Tool '\(name)' is not available in the current view."
        }

        let trace = ToolCallTrace(
            id: pending.start.id,
            name: shortToolName(name),
            argsSummary: summarize(arguments.displayText, limit: 80),
            resultSummary: summarize(result.summary, limit: 100),
            result: result.text,
            ms: formatDuration(callStart.duration(to: clock.now))
        )
        await round.observer.onToolCallComplete?(trace)
        return ToolCallOutcome(result: result, trace: trace, withdrawsTool: withdrawsTool, delegation: delegation)
    }
}
