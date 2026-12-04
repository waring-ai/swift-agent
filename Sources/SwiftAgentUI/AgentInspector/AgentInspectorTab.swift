//
//  AgentInspectorTab.swift
//  SwiftAgentUI
//

/// The ways `AgentInspector` can show an agent.
public enum AgentInspectorTab: String, CaseIterable, Identifiable, Sendable {
    /// Sizes, breakdown, largest parts and cache order.
    case overview
    /// The prompt's sections.
    case prompt
    /// The conversation, turn by turn.
    case conversation
    /// The requests the agent made.
    case requests
    /// The context as JSON.
    case json

    public var id: Self { self }

    public var title: String {
        switch self {
        case .overview: return "Overview"
        case .prompt: return "Prompt"
        case .conversation: return "Conversation"
        case .requests: return "Requests"
        case .json: return "JSON"
        }
    }

    public var systemImage: String {
        switch self {
        case .overview: return "chart.bar.xaxis"
        case .prompt: return "text.alignleft"
        case .conversation: return "bubble.left.and.bubble.right"
        case .requests: return "arrow.up.arrow.down"
        case .json: return "curlybraces"
        }
    }
}
