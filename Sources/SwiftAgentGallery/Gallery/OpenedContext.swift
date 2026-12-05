//
//  OpenedContext.swift
//  SwiftAgentGallery
//
//  A conversation read from a JSON file: an encoded `AgentContext`, such as
//  one the gallery exported, or a plain array of chat messages.
//

import Foundation
import SwiftAgent

/// A conversation opened from a file.
struct OpenedContext: Identifiable {
    // MARK: - Nested types

    enum DecodeError: LocalizedError {
        case unrecognized

        var errorDescription: String? {
            "The file is neither an encoded AgentContext nor an array of chat messages."
        }
    }

    // MARK: - Properties

    let id = UUID()
    let name: String
    let context: AgentContext

    // MARK: - Decoding

    /// Reads `data` as an `AgentContext`, or as `[ChatMessage]` read the way `AgentContext(history:)` reads them.
    static func decode(_ data: Data) throws -> AgentContext {
        let decoder = JSONDecoder()
        if let context = try? decoder.decode(AgentContext.self, from: data) {
            return context
        }
        if let messages = try? decoder.decode([ChatMessage].self, from: data) {
            return AgentContext(history: messages)
        }
        throw DecodeError.unrecognized
    }
}
