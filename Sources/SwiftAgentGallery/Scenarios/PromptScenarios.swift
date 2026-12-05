//
//  PromptScenarios.swift
//  SwiftAgentGallery
//
//  What a prompt is made of: templated sections with their parameters,
//  sections ordered so they defeat the prompt cache, host updates placed in
//  the conversation, and messages that carry images and files.
//

import Foundation
import SwiftAgent

extension MockScenario {
    static let promptAnatomy: MockScenario = {
        let agent = MockAgent(
            identity: AgentIdentity(id: "anatomy", name: "Templated agent"),
            sections: [
                // Deliberately first: a per-turn section ahead of fixed ones invalidates the cache every turn.
                ContextSection(
                    id: "anatomy.clock",
                    kind: .state,
                    title: "Clock",
                    stability: .turn,
                    template: PromptTemplate(key: "anatomy.clock", version: "1", text: "It is {time} on {day}."),
                    parameters: [.text("time", "09:41"), .text("day", "Saturday")]
                ),
                GalleryFixtures.roleSection,
                ContextSection(
                    id: "anatomy.style",
                    kind: .instructions,
                    title: "Style",
                    stability: .fixed,
                    template: PromptTemplate(
                        key: "anatomy.style",
                        version: "2",
                        text: "Write in {language}. Keep answers under {limit} words."
                    ),
                    parameters: [
                        .text("language", "British English"),
                        .text("limit", "80"),
                        .text("tone", "left unused to show an unreferenced parameter")
                    ]
                ),
                GalleryFixtures.memorySection(GalleryFixtures.defaultMemories + [
                    "- The person prefers examples over definitions."
                ]),
                ContextSection(
                    id: "anatomy.example",
                    kind: .example,
                    title: "Example",
                    stability: .fixed,
                    text: "Q: What is a token?\nA: The smallest piece the grammar reads, such as `foo` or `+`."
                )
            ]
        )
        return MockScenario(
            id: "prompt.anatomy",
            title: "Prompt anatomy",
            summary: """
                Templated sections with parameters highlighted where they land, one parameter the template never \
                uses, a per-turn section placed ahead of fixed ones (flagged on the overview as defeating the \
                cache), and a host update placed between turns.
                """,
            category: .prompt,
            systemImage: "doc.text.magnifyingglass",
            steps: [
                .turn(agent, "What is a grammar rule?", replies: [
                    .text("A pattern of tokens, such as `expression := term ('+' term)*`.")
                ]),
                .update(
                    agent,
                    message: "[Update] The branch parser-fixes was rebased onto main.",
                    section: ContextSection(
                        id: "update.rebase",
                        kind: .update,
                        title: "Branch rebased",
                        text: "The branch parser-fixes was rebased onto main."
                    )
                ),
                .turn(agent, "Does the rebase change your answer?", replies: [
                    .text("No. The grammar did not change on main.")
                ])
            ]
        )
    }()

    static let attachments: MockScenario = {
        let agent = GalleryFixtures.researchAgent(identity: AgentIdentity(id: "vision", name: "Vision agent"))
        let log = Data("Fatal error: Unterminated string literal at 1:5\n".utf8)
        return MockScenario(
            id: "prompt.attachments",
            title: "Attachments",
            summary: """
                Prompts carrying an image by reference, an image by URL and a file inline as data, shown with their \
                media types and names in the conversation and in the request.
                """,
            category: .prompt,
            systemImage: "paperclip",
            steps: [
                .turn(agent, content: [
                    .text("Does this screenshot match the failure in the log?"),
                    .image(.reference("asset-7", mimeType: "image/png", name: "failure.png")),
                    .file(.data(log, mimeType: "text/plain", name: "crash.log"))
                ], replies: [
                    .text("Yes: both show the trailing quote left unclosed at column 5.")
                ]),
                .turn(agent, content: [
                    .text("And this one, from the design doc?"),
                    // A literal, well-formed URL: it cannot fail to parse.
                    .image(.url(URL(string: "https://example.com/diagrams/tokenizer.png")!, mimeType: "image/png"))
                ], replies: [
                    .text("That diagram predates quoted strings, so it shows the old behaviour.")
                ])
            ]
        )
    }()
}
