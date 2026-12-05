//
//  MockReply.swift
//  SwiftAgentGallery
//
//  What the scripted model answers one round of a turn with: text that ends
//  the turn, tool calls that continue it, or a failure the loop sees as the
//  endpoint's.
//

import SwiftAgent

/// One scripted model round.
enum MockReply: Sendable {
    /// A reply without tool calls, which ends the turn.
    case text(String)
    /// Tool calls, with optional text said alongside them, which continue the turn.
    case tools([MockToolCall], text: String? = nil)
    /// The endpoint failing the request, which ends the turn with an error.
    case failure(LLMError)

    /// Tool calls with nothing said alongside them.
    static func calls(_ calls: MockToolCall...) -> MockReply {
        .tools(calls)
    }
}

/// A tool call the scripted model makes. `arguments` is sent as written, so a script can send malformed JSON.
struct MockToolCall: Sendable {
    let name: String
    let arguments: String

    init(_ name: String, _ arguments: String = "{}") {
        self.name = name
        self.arguments = arguments
    }
}
