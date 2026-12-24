//
//  AgentScenarios.swift
//  SwiftAgentGallery
//
//  Several agents recording into one store, each with its own conversation,
//  as an app with a coordinator and helpers would.
//

import SwiftAgent

extension MockScenario {
    static let delegation: MockScenario = {
        var agent = GalleryFixtures.researchAgent(identity: AgentIdentity(id: "delegator", name: "Lead agent"))
        agent.delegation = AgentDelegation(maxRounds: 2)
        agent.helperReplies = [
            "delegator.helper-1": [
                .calls(MockToolCall("files__read", #"{"path":"Sources/Parser/Tokenizer.swift"}"#)),
                .text("Quotes toggle `isQuoted`, but the punctuation check also sees the closing quote and drops it.")
            ],
            "delegator.helper-2": [
                .calls(MockToolCall("git__log", #"{"path":"Sources/Parser","since":"30d"}"#)),
                .calls(MockToolCall("search__code", #"{"query":"isQuoted"}"#)),
                .text("1f2e3d4 added quoted strings. Not checked: whether the grammar relies on them.")
            ],
            "delegator.helper-3": [
                .failure(.api(503, "Overloaded"))
            ]
        ]
        return MockScenario(
            id: "agents.delegation",
            title: "Delegating to helpers",
            summary: """
                One `delegate` call with three helpers working at the same time: one finishes, one runs out of rounds \
                and reports what it has, and one fails. The conversation keeps a short record of each; their own \
                requests are under Live. Try "Delegate a parser review" in the playground to watch helpers work.
                """,
            category: .agents,
            systemImage: "arrow.triangle.branch",
            steps: [
                .turn(agent, "Work out why quoted strings break, and check the tests.", replies: [
                    .calls(MockToolCall(AgentDelegation.toolName, GalleryFixtures.delegatedTasks)),
                    .text("""
                        The tokenizer drops the closing quote, since 1f2e3d4. The helper running the tests failed, so \
                        that part is unchecked.
                        """)
                ])
            ]
        )
    }()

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
