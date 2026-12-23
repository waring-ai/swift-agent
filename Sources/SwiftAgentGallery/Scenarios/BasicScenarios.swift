//
//  BasicScenarios.swift
//  SwiftAgentGallery
//
//  Conversations without tools: the smallest request the loop makes, a few
//  turns building on each other, and a long session for scrolling.
//

import SwiftAgent

extension MockScenario {
    static let singleAnswer = MockScenario(
        id: "basics.single-answer",
        title: "Single answer",
        summary: "One turn, one round, no tools. The smallest request the loop sends: a system prompt and a question.",
        category: .basics,
        systemImage: "text.bubble",
        steps: [
            .turn(
                MockAgent(identity: AgentIdentity(id: "helper", name: "Helper"), sections: [GalleryFixtures.roleSection]),
                "What does the tokenizer do?",
                replies: [.text("It splits text into tokens on whitespace and punctuation, keeping quoted strings whole.")]
            )
        ]
    )

    static let multiTurnChat: MockScenario = {
        let agent = MockAgent(
            identity: AgentIdentity(id: "pair", name: "Pairing agent"),
            sections: [
                GalleryFixtures.roleSection,
                ContextSection(
                    id: "pair.persona",
                    kind: .persona,
                    title: "Persona",
                    stability: .fixed,
                    text: "Be brief. Prefer one concrete suggestion over a list of options."
                ),
                GalleryFixtures.memorySection()
            ]
        )
        return MockScenario(
            id: "basics.multi-turn",
            title: "Multi-turn chat",
            summary: """
                Three turns on one conversation. Each request resends the whole history; the Requests tab shows the \
                cached prefix growing.
                """,
            category: .basics,
            systemImage: "bubble.left.and.bubble.right",
            steps: [
                .turn(agent, "Should quoted strings be one token?", replies: [
                    .text("Yes. Splitting inside quotes loses the string's boundaries, and the grammar needs them.")
                ]),
                .turn(agent, "What about escaped quotes inside them?", replies: [
                    .text("Treat a backslash as escaping the next character, so \\\" stays inside the string.")
                ]),
                .turn(agent, "Write that as a test name.", replies: [
                    .text("`testEscapedQuoteStaysInsideString`")
                ])
            ]
        )
    }()

    static let longSession: MockScenario = {
        let agent = GalleryFixtures.researchAgent(
            identity: AgentIdentity(id: "long", name: "Long-running agent"),
            compaction: .archive(tokenThreshold: 3_000)
        )
        let paths = GalleryFixtures.files.keys.sorted()
        let steps = (1...16).map { turn -> MockStep in
            let path = paths[turn % paths.count]
            let replies: [MockReply] = turn.isMultiple(of: 3)
                ? [.text("Turn \(turn): nothing to read; the answer is in the conversation already.")]
                : [
                    .calls(MockToolCall("files__read", #"{"path":"\#(path)"}"#)),
                    .text("Turn \(turn): read \(path); it is consistent with what we found before.")
                ]
            return .turn(agent, "Step \(turn): check \(path) again.", replies: replies)
        }
        return MockScenario(
            id: "basics.long-session",
            title: "Long session",
            summary: """
                Sixteen turns with tool calls that nearly fill a small context, for scrolling, filtering and seeing the \
                gauge warn before compaction.
                """,
            category: .basics,
            systemImage: "text.line.last.and.arrowtriangle.forward",
            steps: steps
        )
    }()
}
