//
//  AgentScenarios.swift
//  SwiftAgentGallery
//
//  Several agents recording into one store, each with its own conversation,
//  as an app with a coordinator and helpers would.
//

import SwiftAgent

extension MockScenario {
    static let coordinatorAndHelpers: MockScenario = {
        // Small enough that these short conversations visibly fill their contexts.
        let compaction = AgentCompactionStrategy.archive(tokenThreshold: 250)
        let coordinator = MockAgent(
            identity: AgentIdentity(id: "coordinator", name: "Coordinator"),
            sections: [
                ContextSection(
                    id: "coordinator.role",
                    kind: .instructions,
                    title: "Role",
                    stability: .fixed,
                    text: "You coordinate a researcher and a tester. Split the work, then combine their findings."
                )
            ],
            compaction: compaction
        )
        let researcher = GalleryFixtures.researchAgent(
            identity: AgentIdentity(id: "helper.researcher", name: "Researcher", parentID: "coordinator"),
            compaction: compaction
        )
        var tester = GalleryFixtures.researchAgent(
            identity: AgentIdentity(id: "helper.tester", name: "Tester", parentID: "coordinator"),
            compaction: compaction
        )
        tester.model = "fast-small"
        return MockScenario(
            id: "agents.coordinator",
            title: "Coordinator and helpers",
            summary: """
                Three agents sharing one inspector store. Pick an agent to see its own conversation and requests, \
                or switch to Live to see every agent's requests together.
                """,
            category: .agents,
            systemImage: "person.3",
            steps: [
                .turn(coordinator, "Find out why the quoted-string test fails.", replies: [
                    .text("I'll ask the researcher for the history and the tester for the failure.")
                ]),
                .turn(researcher, "Which commit changed quoted strings?", replies: [
                    .calls(MockToolCall("git__log", #"{"path":"Sources/Parser/Tokenizer.swift","since":"30d"}"#)),
                    .text("1f2e3d4 added quoted-string handling.")
                ]),
                .turn(tester, "Run the tokenizer tests and report failures.", replies: [
                    .calls(MockToolCall("shell__test", #"{"filter":"TokenizerTests"}"#)),
                    .text("testKeepsQuotedStrings fails: the closing quote is missing.")
                ]),
                .turn(coordinator, "Researcher: 1f2e3d4. Tester: closing quote missing. Conclusion?", replies: [
                    .text("1f2e3d4 appends the closing quote after leaving the quoted state, so it is dropped.")
                ])
            ]
        )
    }()
}
