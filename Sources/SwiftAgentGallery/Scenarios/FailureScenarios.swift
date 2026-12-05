//
//  FailureScenarios.swift
//  SwiftAgentGallery
//
//  Requests the endpoint fails. A failed turn loses its entries, as a real
//  one does, so the conversation carries on from before it.
//

import SwiftAgent

extension MockScenario {
    static let endpointFailures: MockScenario = {
        let agent = GalleryFixtures.researchAgent(identity: AgentIdentity(id: "flaky", name: "Flaky endpoint"))
        return MockScenario(
            id: "failures.endpoint",
            title: "Endpoint failures",
            summary: """
                A turn rate-limited in its second round, a turn whose response cannot be read, then a turn that \
                succeeds. Failed requests show their error in the requests tab; the banner lists the failed steps.
                """,
            category: .failures,
            systemImage: "bolt.horizontal.circle",
            steps: [
                .turn(agent, "Summarize the tokenizer.", replies: [
                    .calls(MockToolCall("files__read", #"{"path":"Sources/Parser/Tokenizer.swift"}"#)),
                    .failure(.api(429, "Rate limit reached for frontier-large. Retry after 20s."))
                ]),
                .turn(agent, "Try again.", replies: [
                    .failure(.badResponse("Expected 'choices' in the response body."))
                ]),
                .turn(agent, "One more time.", replies: [
                    .calls(MockToolCall("files__read", #"{"path":"Sources/Parser/Tokenizer.swift"}"#)),
                    .text("It splits on whitespace and punctuation and keeps quoted strings whole.")
                ])
            ]
        )
    }()
}
