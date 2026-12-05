//
//  MockStep.swift
//  SwiftAgentGallery
//
//  One step of a scenario: a turn an agent runs through the real agent loop,
//  or a message the host places in an agent's conversation between turns.
//

import SwiftAgent

/// One step of a `MockScenario`, run in order.
enum MockStep: Sendable {
    /// `agent` runs a turn for `content`, the scripted model answering its rounds with `replies`.
    case turn(MockAgent, content: [ChatContentPart], replies: [MockReply])
    /// The host adds `message` to `agent`'s conversation, described by `section`, as an app does for updates.
    case update(MockAgent, message: String, section: ContextSection)

    /// A turn whose prompt is text alone.
    static func turn(_ agent: MockAgent, _ prompt: String, replies: [MockReply]) -> MockStep {
        .turn(agent, content: [.text(prompt)], replies: replies)
    }

    var agent: MockAgent {
        switch self {
        case .turn(let agent, _, _), .update(let agent, _, _):
            return agent
        }
    }
}
