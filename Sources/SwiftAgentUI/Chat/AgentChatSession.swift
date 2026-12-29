//
//  AgentChatSession.swift
//  SwiftAgentUI
//
//  A conversation with one agent, for a chat UI: send a message, watch the
//  agent's tool calls as they run, stop it, and retry or edit a message the
//  agent couldn't answer. Each turn runs through the agent loop; the session
//  keeps the conversation it returns.
//

import Combine
import Foundation
import SwiftAgent

/// One agent conversation that a chat view sends messages into and follows.
///
/// A turn that fails or is stopped keeps its prompt in `pendingPrompt` so the person can retry it or take it back to
/// edit. If its tools had already run, the conversation keeps the prompt and what they did, and a retry carries on from
/// there rather than running them again. Otherwise the conversation stays as it was before the turn.
@MainActor
public final class AgentChatSession: ObservableObject {
    // MARK: - Nested types

    /// Runs one turn: the conversation so far and the person's prompt in, the turn's result out. Pass `observer` to
    /// the agent loop so the session can follow tool calls and spend, and keep the work of a turn that fails. The prompt
    /// is empty when a retry carries on from that work; the agent loop then adds no message.
    public typealias Turn = @Sendable (
        _ context: AgentContext,
        _ prompt: [ChatContentPart],
        _ observer: AgentLoopObserver
    ) async throws -> AgentTurnResult

    /// What the session is doing.
    public enum Status: Sendable, Equatable {
        case idle
        /// A turn is running.
        case working
        /// The last turn failed, with this message.
        case failed(String)
        /// The last turn was stopped before the agent replied.
        case stopped
    }

    // MARK: - Properties

    /// The conversation, as of the last turn that finished, or as far as a turn that failed or was stopped got.
    @Published public private(set) var context: AgentContext
    @Published public private(set) var status: Status = .idle
    /// The prompt of the running turn, or of the turn that failed or was stopped, until it is retried or discarded.
    @Published public private(set) var pendingPrompt: [ChatContentPart]?
    /// The running turn's tool calls, as they start and finish.
    @Published public private(set) var activeSteps: [ChatToolStep] = []
    /// What the session's turns have spent, failed turns included, as the agent loop reported it.
    @Published public private(set) var spend: Spend = .zero
    /// How far the context has grown towards its next compaction, kept up while a turn runs. Nil when the session's
    /// compaction has no such point, or before the first turn of a session that wasn't given its `compaction`.
    @Published public private(set) var contextUsage: ContextUsage?

    /// The agent this conversation is with, for headers.
    public let agent: AgentIdentity?

    private let turn: Turn
    /// How the turns compact, when the host said, to measure a conversation no turn has reported on.
    private let compaction: (any AgentContextCompactor)?
    private var task: Task<Void, Never>?
    /// Counts turns, so a stopped turn that finishes late changes nothing.
    private var generation = 0
    /// The conversation as far as the running turn has got, once its tools have run.
    private var progress: (context: AgentContext, usage: ContextUsage?)?
    /// How full `context` is, to go back to when a turn that added nothing to it ends.
    private var settledUsage: ContextUsage?
    /// What the latest turn last reported.
    private var reportedUsage: ContextUsage?
    /// Whether `context` already holds `pendingPrompt`, with work done for it.
    private var isPendingPromptInContext = false
    /// The turn just stopped, which may still report what its tools did until another turn starts.
    private var stoppedGeneration: Int?

    // MARK: - Init

    /// A session that runs each turn with `turn`, for hosts that call the agent loop themselves. Turns report how full
    /// the context is as they run; pass the `compaction` they use to know it before the first one too.
    public init(
        context: AgentContext = AgentContext(),
        agent: AgentIdentity? = nil,
        compaction: (any AgentContextCompactor)? = nil,
        turn: @escaping Turn
    ) {
        self.context = context
        self.agent = agent
        self.compaction = compaction
        self.turn = turn
        settledUsage = compaction?.contextUsage(of: context)
        contextUsage = settledUsage
    }

    /// A session that runs each turn with `AgentLoop.runConversationalTurn` and these settings.
    public convenience init(
        context: AgentContext = AgentContext(),
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        retryPolicy: LLMRetryPolicy = .none,
        provider: any AgentToolProvider,
        delegation: AgentDelegation? = nil,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.archive(),
        maxConcurrentToolCalls: Int = 1,
        maxIterations: Int? = nil,
        temperature: Double = 0.2,
        agent: AgentIdentity? = nil
    ) {
        self.init(context: context, agent: agent, compaction: compaction) { context, prompt, observer in
            try await AgentLoop.runConversationalTurn(
                context: context,
                userContent: prompt,
                model: model,
                temperature: temperature,
                maxIterations: maxIterations,
                maxConcurrentToolCalls: maxConcurrentToolCalls,
                compaction: compaction,
                connection: connection,
                llm: llm,
                retryPolicy: retryPolicy,
                provider: provider,
                delegation: delegation,
                observer: observer,
                agent: agent
            )
        }
    }

    // MARK: - Reading

    public var isWorking: Bool { status == .working }

    /// The conversation as chat items, with the pending prompt and the running turn's tool calls after it.
    public var timeline: [ChatTimelineItem] {
        var items = ChatTimelineItem.items(in: context)
        if let pendingPrompt, !isPendingPromptInContext {
            let text = pendingPrompt.compactMap(\.text).joined(separator: "\n")
            let attachments = pendingPrompt.compactMap(\.attachment)
            items.append(ChatTimelineItem(id: "pending.prompt", content: .user(text: text, attachments: attachments)))
        }
        if !activeSteps.isEmpty {
            items.append(ChatTimelineItem(id: "pending.tools", content: .tools(activeSteps)))
        }
        return items
    }

    // MARK: - Sending

    /// Sends `text` and `attachments` as the next turn's prompt. Returns false, sending nothing, while a turn runs or
    /// when there is nothing to send.
    @discardableResult
    public func send(_ text: String, attachments: [ChatContentPart] = []) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return send((trimmed.isEmpty ? [] : [.text(trimmed)]) + attachments)
    }

    /// Sends `prompt` as the next turn's prompt. Returns false, sending nothing, while a turn runs or when
    /// `prompt` is empty.
    @discardableResult
    public func send(_ prompt: [ChatContentPart]) -> Bool {
        guard !isWorking, !prompt.isEmpty else { return false }
        run(prompt)
        return true
    }

    /// Tries the turn that failed or was stopped again, carrying on from any work its tools did.
    public func retry() {
        guard !isWorking, let pendingPrompt else { return }
        run(isPendingPromptInContext ? [] : pendingPrompt)
    }

    /// Forgets the prompt of the turn that failed or was stopped, returning it so a composer can offer it to edit. Work
    /// its tools did stays in the conversation.
    @discardableResult
    public func discardPendingPrompt() -> [ChatContentPart]? {
        guard !isWorking else { return nil }
        let prompt = pendingPrompt
        pendingPrompt = nil
        isPendingPromptInContext = false
        status = .idle
        return prompt
    }

    /// Stops the running turn. The conversation keeps what its tools have done.
    public func stop() {
        guard isWorking else { return }
        stoppedGeneration = generation
        generation += 1
        task?.cancel()
        keepProgress()
        activeSteps = []
        status = .stopped
    }

    /// Replaces the conversation, stopping any running turn, to start over or to restore a saved one.
    public func reset(to context: AgentContext = AgentContext()) {
        stop()
        stoppedGeneration = nil
        self.context = context
        settle(compaction?.contextUsage(of: context))
        pendingPrompt = nil
        isPendingPromptInContext = false
        activeSteps = []
        spend = .zero
        status = .idle
    }

    /// Waits until the running turn, if any, has finished.
    public func waitUntilIdle() async {
        await task?.value
    }

    // MARK: - Running

    /// Runs a turn with `prompt`, or one that carries on from the pending prompt's work when it is empty.
    private func run(_ prompt: [ChatContentPart]) {
        generation += 1
        stoppedGeneration = nil
        progress = nil
        reportedUsage = nil
        let current = generation
        let context = self.context
        let turn = self.turn
        let observer = makeObserver(generation: current)
        if !prompt.isEmpty {
            pendingPrompt = prompt
            isPendingPromptInContext = false
        }
        activeSteps = []
        status = .working
        task = Task { [weak self] in
            do {
                let result = try await turn(context, prompt, observer)
                self?.finish(current, with: result)
            } catch {
                self?.fail(current, with: error)
            }
        }
    }

    private func finish(_ turn: Int, with result: AgentTurnResult) {
        guard turn == generation else { return }
        context = result.context
        settle(reportedUsage ?? compaction?.contextUsage(of: context))
        progress = nil
        pendingPrompt = nil
        isPendingPromptInContext = false
        activeSteps = []
        status = .idle
    }

    private func fail(_ turn: Int, with error: any Error) {
        guard turn == generation else { return }
        keepProgress()
        activeSteps = []
        if error is CancellationError {
            status = .stopped
        } else if case AgentLoopError.cancelled? = error as? AgentLoopError {
            status = .stopped
        } else {
            status = .failed((error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
    }

    /// Takes on what the turn that just ended did before it failed or was stopped, if its tools ran.
    private func keepProgress() {
        guard let progress else {
            settle(settledUsage)
            return
        }
        context = progress.context
        settle(progress.usage)
        self.progress = nil
        isPendingPromptInContext = pendingPrompt != nil
    }

    /// Shows `usage` as how full `context` is.
    private func settle(_ usage: ContextUsage?) {
        settledUsage = usage
        contextUsage = usage
    }

    // MARK: - Observing

    private func makeObserver(generation: Int) -> AgentLoopObserver {
        AgentLoopObserver(
            onSpend: { [weak self] delta in
                await self?.record(delta)
                return nil
            },
            onToolCallComplete: { [weak self] trace in
                await self?.toolFinished(trace, generation: generation)
            },
            onToolCallStarted: { [weak self] start in
                await self?.toolStarted(start, generation: generation)
            },
            onContextUpdate: { [weak self] context in
                await self?.contextUpdated(context, generation: generation)
            },
            onContextUsage: { [weak self] usage in
                await self?.usageReported(usage, generation: generation)
            },
            onDelegation: { [weak self] call, event in
                await self?.delegationChanged(event, call: call, generation: generation)
            }
        )
    }

    private func record(_ delta: Spend) {
        spend += delta
    }

    private func contextUpdated(_ context: AgentContext, generation: Int) {
        guard generation == self.generation || generation == stoppedGeneration else { return }
        progress = (context, reportedUsage ?? compaction?.contextUsage(of: context))
        if generation == stoppedGeneration { keepProgress() }
    }

    /// A stopped turn's usage is kept only for the `contextUpdated` that may follow it.
    private func usageReported(_ usage: ContextUsage, generation: Int) {
        guard generation == self.generation || generation == stoppedGeneration else { return }
        reportedUsage = usage
        if generation == self.generation {
            contextUsage = usage
        }
    }

    private func toolStarted(_ start: ToolCallStart, generation: Int) {
        guard generation == self.generation else { return }
        activeSteps.append(ChatToolStep(start))
    }

    private func toolFinished(_ trace: ToolCallTrace, generation: Int) {
        guard generation == self.generation,
              let index = activeSteps.firstIndex(where: { $0.id == trace.id.uuidString }) else { return }
        activeSteps[index].finish(with: trace)
    }

    private func delegationChanged(_ event: DelegationEvent, call: ToolCallStart.ID, generation: Int) {
        guard generation == self.generation,
              let index = activeSteps.firstIndex(where: { $0.id == call.uuidString }) else { return }
        activeSteps[index].apply(event)
    }
}
