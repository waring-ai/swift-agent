//
//  ContextCategory.swift
//  SwiftAgentUI
//
//  What a slice of a context or request is, for breakdowns and colouring:
//  a kind of prompt section, a kind of conversation entry, or the tool
//  definitions a request offers.
//

import SwiftAgent

/// What a part of a context or request is.
public enum ContextCategory: Sendable, Hashable {
    /// Prompt sections of one kind.
    case prompt(ContextSection.Kind)
    /// Conversation entries of one kind.
    case conversation(ContextEntry.Kind)
    /// The tool definitions a request offers the model.
    case tools
    /// Text nothing describes, such as a system prompt a host built without sections.
    case undescribed

    /// A short name for the category, as legends show it.
    public var label: String {
        switch self {
        case .prompt(let kind): return kind.rawValue.capitalized
        case .conversation(let kind): return kind.label
        case .tools: return "Tool definitions"
        case .undescribed: return "Undescribed"
        }
    }

    /// Whether the category is part of the prompt rather than the conversation.
    public var isPrompt: Bool {
        if case .prompt = self { return true }
        return false
    }
}

public extension ContextEntry.Kind {
    /// A short name for the kind, as badges and legends show it.
    var label: String {
        switch self {
        case .user: return "User"
        case .assistant: return "Assistant"
        case .toolResult: return "Tool result"
        case .summary: return "Summary"
        case .update: return "Update"
        case .other: return "Other"
        }
    }
}
