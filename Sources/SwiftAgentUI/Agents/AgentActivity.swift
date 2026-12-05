//
//  AgentActivity.swift
//  SwiftAgentUI
//
//  What an agent is doing, in the words and colours every agent view uses,
//  so a roster, a map and a chat header agree.
//

import SwiftUI

/// What an agent is doing, as a person needs to know it.
public enum AgentActivity: Sendable, Equatable {
    /// It has had no turn yet.
    case notStarted
    /// It finished its last turn and waits for the next.
    case idle
    /// It is taking a turn; the text says what it is doing, such as "Running tests".
    case working(String?)
    /// Its last turn failed, with why.
    case failed(String)
    /// Its last turn was stopped before it replied.
    case stopped

    /// A chat session's status as an activity.
    public init(_ status: AgentChatSession.Status) {
        switch status {
        case .idle: self = .idle
        case .working: self = .working(nil)
        case .failed(let message): self = .failed(message)
        case .stopped: self = .stopped
        }
    }

    // MARK: - Presentation

    /// A few words for a status line.
    public var title: String {
        switch self {
        case .notStarted: return "Not started"
        case .idle: return "Ready"
        case .working(let detail): return detail ?? "Working…"
        case .failed: return "Couldn't reply"
        case .stopped: return "Stopped"
        }
    }

    /// The colour of the agent's status dot.
    public var color: Color {
        switch self {
        case .notStarted: return .secondary.opacity(0.6)
        case .idle: return .green
        case .working: return .blue
        case .failed: return .red
        case .stopped: return .secondary
        }
    }

    public var isWorking: Bool {
        if case .working = self { return true }
        return false
    }

    /// The failure's reason, for help text.
    var failure: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

/// A small dot in an activity's colour, pulsing while the agent works.
struct AgentActivityDot: View {
    let activity: AgentActivity
    var size: CGFloat = 7

    var body: some View {
        Circle()
            .fill(activity.color)
            .frame(width: size, height: size)
            .overlay {
                if activity.isWorking {
                    TimelineView(.animation) { timeline in
                        let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                        Circle()
                            .stroke(activity.color, lineWidth: 1.5)
                            .scaleEffect(1 + phase * 1.6)
                            .opacity(1 - phase)
                    }
                }
            }
            .accessibilityHidden(true)
    }
}
