//
//  ConversationReplay.swift
//  SwiftAgentUI
//
//  The steps one or more agents took, in order, with a position to pause at,
//  step through or play from. While it follows the latest step, steps the
//  host records appear as they arrive; paused, the agents keep working and
//  the view stays where it is.
//

import Foundation
import SwiftAgent

/// The entries of one or more agents' conversations in the order they happened, with a position to look back from.
///
/// Record each agent's context as it changes with `record(_:for:)`; only entries not seen before become new steps,
/// so recording the same context again changes nothing. `entries(for:)` gives an agent's conversation as it stood at
/// the position, to show in a transcript.
@MainActor
public final class ConversationReplay: ObservableObject {
    // MARK: - Nested types

    /// One entry added to one agent's conversation.
    public struct Step: Identifiable, Sendable, Equatable {
        public let agent: AgentIdentity
        public var entry: ContextEntry

        public init(agent: AgentIdentity, entry: ContextEntry) {
            self.agent = agent
            self.entry = entry
        }

        public var id: String { "\(agent.id)/\(entry.id)" }

        /// What happened, in a line: "Researcher: Commit log", "Asked Tester: “Run the tests”".
        public var summary: String {
            let name = agent.name
            let message = entry.message
            switch entry.kind {
            case .user:
                return "Asked \(name): “\(Self.line(message.content))”"
            case .assistant:
                if let calls = message.tool_calls, !calls.isEmpty {
                    let steps = calls.map { ChatToolStep(call: $0, result: nil) }
                    let titles = steps.map { [$0.title, $0.subject].compactMap { $0 }.joined(separator: " ") }
                    return "\(name): \(titles.joined(separator: ", "))"
                }
                return "\(name): “\(Self.line(message.content))”"
            case .toolResult:
                let tool = message.name.map { ChatToolStep(id: "", name: $0).title } ?? "A tool"
                return ChatToolStep.state(of: message.content ?? "") == .failed
                    ? "\(tool) failed for \(name)"
                    : "\(tool) answered \(name)"
            case .summary:
                return "\(name)'s earlier messages were summarized"
            case .update:
                return "Update for \(name): \(Self.line(message.content))"
            case .other:
                return "\(name): \(Self.line(message.content))"
            }
        }

        private static func line(_ text: String?, limit: Int = 90) -> String {
            let first = (text ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let trimmed = first.trimmingCharacters(in: .whitespaces)
            return trimmed.count > limit ? String(trimmed.prefix(limit)) + "…" : trimmed
        }
    }

    /// Whether the position follows the latest step, stays put, or moves forward on its own.
    public enum Mode: Sendable, Equatable {
        case live
        case paused
        case playing
    }

    // MARK: - Properties

    /// The playback speeds the replay bar offers.
    public static let speeds: [Double] = [1, 2, 4, 8]

    @Published public private(set) var steps: [Step] = []
    /// How many steps are shown, from 0 (none) to `steps.count` (all).
    @Published public private(set) var position = 0
    @Published public private(set) var mode: Mode
    @Published public var speed: Double = 1
    /// Whether steps are still arriving, such as while agents run. The replay bar says Live only then.
    @Published public var isReceiving = false
    /// How long playing at 1× stays on each step.
    public var stepInterval: Duration

    private var indexByID: [String: Int] = [:]
    private var player: Task<Void, Never>?

    // MARK: - Init

    /// `isLive` starts at the latest step, following new ones; otherwise it starts paused before the first.
    public init(steps: [Step] = [], isLive: Bool = true, stepInterval: Duration = .milliseconds(900)) {
        mode = isLive ? .live : .paused
        self.stepInterval = stepInterval
        load(steps)
        position = isLive ? self.steps.count : 0
    }

    /// One agent's conversation as steps.
    public convenience init(context: AgentContext, agent: AgentIdentity, isLive: Bool = false) {
        self.init(steps: context.entries.map { Step(agent: agent, entry: $0) }, isLive: isLive)
    }

    // MARK: - Reading

    public var isLive: Bool { mode == .live }
    public var isPlaying: Bool { mode == .playing }

    /// The step the position is at, the last one shown; nil before the first.
    public var current: Step? {
        position > 0 && position <= steps.count ? steps[position - 1] : nil
    }

    /// Every agent with a step, in the order each first appears.
    public var agents: [AgentIdentity] {
        var seen: Set<String> = []
        return steps.compactMap { seen.insert($0.agent.id).inserted ? $0.agent : nil }
    }

    /// `agentID`'s entries as they stood at the position. An entry folded into a summary that comes later shows as
    /// it was before that summary.
    public func entries(for agentID: String) -> [ContextEntry] {
        let shown = steps.prefix(position).filter { $0.agent.id == agentID }.map(\.entry)
        let ids = Set(shown.map(\.id))
        return shown.map { entry in
            guard case .summarized(let summary?) = entry.state, !ids.contains(summary) else { return entry }
            var earlier = entry
            earlier.state = .active
            return earlier
        }
    }

    /// Whether `agentID` has any step shown at the position.
    public func hasStarted(_ agentID: String) -> Bool {
        steps.prefix(position).contains { $0.agent.id == agentID }
    }

    // MARK: - Recording

    /// Adds `context`'s entries not seen before as `agent`'s steps, and updates those that changed, such as entries
    /// a summary folded. While live, the position moves to the newest.
    public func record(_ context: AgentContext, for agent: AgentIdentity) {
        for entry in context.entries {
            append(entry, for: agent)
        }
    }

    /// Adds `entry` as `agent`'s next step, or updates it when it was recorded before.
    public func append(_ entry: ContextEntry, for agent: AgentIdentity) {
        let step = Step(agent: agent, entry: entry)
        if let index = indexByID[step.id] {
            if steps[index].entry != entry {
                steps[index].entry = entry
            }
            return
        }
        indexByID[step.id] = steps.count
        steps.append(step)
        if mode == .live {
            position = steps.count
        }
    }

    /// Replaces every step, keeping the mode; a live replay moves to the newest, any other to the start.
    public func reset(to steps: [Step] = []) {
        player?.cancel()
        if mode == .playing { mode = .paused }
        load(steps)
        position = mode == .live ? self.steps.count : 0
    }

    // MARK: - Moving

    /// Stays at the current step while new ones keep arriving.
    public func pause() {
        player?.cancel()
        mode = .paused
    }

    /// Moves forward a step at a time, at `speed`, until it reaches the latest and follows it live.
    public func play() {
        guard mode != .live else { return }
        if position >= steps.count {
            goLive()
            return
        }
        mode = .playing
        player?.cancel()
        player = Task { [weak self] in
            while let self, self.mode == .playing {
                let interval = self.stepInterval / max(self.speed, 0.25)
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, self.mode == .playing else { return }
                self.advance()
            }
        }
    }

    public func togglePlaying() {
        isPlaying ? pause() : play()
    }

    /// Pauses and moves one step forward; at the latest, it follows live again.
    public func step() {
        player?.cancel()
        if position >= steps.count - 1 {
            goLive()
        } else {
            mode = .paused
            position += 1
        }
    }

    /// Pauses and moves one step back.
    public func stepBack() {
        seek(to: position - 1)
    }

    /// Pauses at `newPosition`, kept within the steps.
    public func seek(to newPosition: Int) {
        player?.cancel()
        mode = .paused
        position = min(max(newPosition, 0), steps.count)
    }

    /// Shows the latest step and follows new ones.
    public func goLive() {
        player?.cancel()
        mode = .live
        position = steps.count
    }

    // MARK: - Private helpers

    private func advance() {
        if position < steps.count {
            position += 1
        }
        if position >= steps.count {
            goLive()
        }
    }

    private func load(_ newSteps: [Step]) {
        steps = []
        indexByID = [:]
        for step in newSteps where indexByID[step.id] == nil {
            indexByID[step.id] = steps.count
            steps.append(step)
        }
    }
}
