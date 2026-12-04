//
//  ContextPalette.swift
//  SwiftAgentUI
//
//  One colour per kind of context, so a section, an entry and its slice of a
//  breakdown read as the same thing wherever they appear.
//

import SwiftAgent
import SwiftUI

/// The colours inspector views give each kind of context.
public enum ContextPalette {
    /// The colour of `category`.
    public static func color(for category: ContextCategory) -> Color {
        switch category {
        case .prompt(let kind): return color(for: kind)
        case .conversation(let kind): return color(for: kind)
        case .tools: return .red
        case .undescribed: return .gray
        }
    }

    /// The colour of a prompt section of `kind`. Kinds a host names itself get a steady colour of their own.
    public static func color(for kind: ContextSection.Kind) -> Color {
        switch kind {
        case .instructions: return .blue
        case .persona: return .purple
        case .memory: return .indigo
        case .state: return .teal
        case .skills: return .cyan
        case .update: return .yellow
        case .summary: return .brown
        case .example: return .mint
        default:
            let spare: [Color] = [.orange, .pink, .green, .purple, .teal]
            let hash = kind.rawValue.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
            return spare[hash % spare.count]
        }
    }

    /// The colour of a conversation entry of `kind`.
    public static func color(for kind: ContextEntry.Kind) -> Color {
        switch kind {
        case .user: return .green
        case .assistant: return .pink
        case .toolResult: return .orange
        case .summary: return .brown
        case .update: return .yellow
        case .other: return .gray
        }
    }

    /// Colours for telling a section's parameters apart, used in turn.
    static let parameters: [Color] = [.blue, .purple, .orange, .teal, .pink, .green, .indigo]
}
