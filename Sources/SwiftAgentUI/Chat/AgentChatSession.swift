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
/// A turn that fails or is stopped leaves the conversation as it was before the turn, and keeps its prompt in
/// `pendingPrompt` so the person can retry it or take it back to edit.
@MainActor
public final class AgentChatSession: ObservableObject {
    // MARK: - Nested types

    /// Runs one turn: the conversation so far and the person's prompt in, the turn's result out. Pass `observer` to
    /// the agent loop so the session can follow tool calls and spend.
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

    /// The conversation, as of the last turn that finished.
    @Published public private(set) var context: AgentContext
    @Published public private(set) var status: Status = .idle
    /// The prompt of the running turn, or of the turn that failed or was stopped, until it is retried or discarded.
    @Published public private(set) var pendingPrompt: [ChatContentPart]?
    /// The running turn's tool calls, as they start and finish.
    @Published public private(set) var activeSteps: [ChatToolStep] = []
    /// What the session's turns have spent, failed turns included, as the agent loop reported it.
    @Published public private(set) var spend: Spend = .zero

    /// The agent this conversation is with, for headers.
    public let agent: AgentIdentity?

    private let turn: Turn
    private var task: Task<Void, Never>?
    /// Counts turns, so a stopped turn that finishes late changes nothing.
    private var generation = 0

    // MARK: - Init

    /// A session that runs each turn with `turn`, for hosts that call the agent loop themselves.
    public init(context: AgentContext = AgentContext(), agent: AgentIdentity? = nil, turn: @escaping Turn) {
        self.context = context
        self.agent = agent
        self.turn = turn
    }

    /// A session that runs each turn with `AgentLoop.runConversationalTurn` and these settings.
    public convenience init(
        context: AgentContext = AgentContext(),
        model: String,
        connection: LLMSnapshot,
        llm: any AgentLLMClient,
        provider: any AgentToolProvider,
        compaction: any AgentContextCompactor = AgentCompactionStrategy.none,
        maxConcurrentToolCalls: Int = 1,
        maxIterations: Int? = nil,
        temperature: Double = 0.2,
        agent: AgentIdentity? = nil
    ) {
        self.init(context: context, agent: agent) { context, prompt, observer in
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
                provider: provider,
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
        if let pendingPrompt {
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

    /// Sends the prompt of the turn that failed or was stopped again.
    public func retry() {
        guard !isWorking, let pendingPrompt else { return }
        run(pendingPrompt)
    }

    /// Forgets the prompt of the turn that failed or was stopped, returning it so a composer can offer it to edit.
    @discardableResult
    public func discardPendingPrompt() -> [ChatContentPart]? {
        guard !isWorking else { return nil }
        let prompt = pendingPrompt
        pendingPrompt = nil
        status = .idle
        return prompt
    }

    /// Stops the running turn. The conversation stays as it was before the turn.
    public func stop() {
        guard isWorking else { return }
        generation += 1
        task?.cancel()
        activeSteps = []
        status = .stopped
    }

    /// Replaces the conversation, stopping any running turn, to start over or to restore a saved one.
    public func reset(to context: AgentContext = AgentContext()) {
        stop()
        self.context = context
        pendingPrompt = nil
        activeSteps = []
        spend = .zero
        status = .idle
    }

    /// Waits until the running turn, if any, has finished.
    public func waitUntilIdle() async {
        await task?.value
    }

    // MARK: - Running

    private func run(_ prompt: [ChatContentPart]) {
        generation += 1
        let current = generation
        let context = self.context
        let turn = self.turn
        let observer = makeObserver(generation: current)
        pendingPrompt = prompt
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
        pendingPrompt = nil
        activeSteps = []
        status = .idle
    }

    private func fail(_ turn: Int, with error: any Error) {
        guard turn == generation else { return }
        activeSteps = []
        if error is CancellationError {
            status = .stopped
        } else if case AgentLoopError.cancelled? = error as? AgentLoopError {
            status = .stopped
        } else {
            status = .failed((error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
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
            }
        )
    }

    private func record(_ delta: Spend) {
        spend += delta
    }

    private func toolStarted(_ start: ToolCallStart, generation: Int) {
        guard generation == self.generation else { return }
        activeSteps.append(ChatToolStep(id: start.id.uuidString, name: start.name, arguments: start.arguments))
    }

    private func toolFinished(_ trace: ToolCallTrace, generation: Int) {
        guard generation == self.generation,
              let index = activeSteps.firstIndex(where: { $0.id == trace.id.uuidString }) else { return }
        activeSteps[index].state = ChatToolStep.state(of: trace.resultSummary)
        activeSteps[index].result = trace.resultSummary
        activeSteps[index].duration = trace.ms
    }
}
