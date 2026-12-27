//
//  CompactionScenarios.swift
//  SwiftAgentGallery
//
//  Each compaction strategy at a size small enough to see it work: masking
//  old tool output, folding history into an LLM summary, and projecting the
//  latest turns while keeping the rest searchable.
//

import SwiftAgent

extension MockScenario {
    static let observationMasking: MockScenario = {
        let agent = GalleryFixtures.researchAgent(
            identity: AgentIdentity(id: "masking", name: "Masking agent"),
            compaction: .observationMasking(window: 1, minCharactersToMask: 200)
        )
        let reads = ["Sources/Parser/Grammar.swift", "Sources/Parser/Tokenizer.swift", "Tests/ParserTests/TokenizerTests.swift"]
        let steps = reads.enumerated().map { index, path -> MockStep in
            .turn(agent, "Read \(path).", replies: [
                .calls(MockToolCall("files__read", #"{"path":"\#(path)"}"#)),
                .text("Read \(path) (\(index + 1) of \(reads.count)).")
            ])
        }
        return MockScenario(
            id: "compaction.observation-masking",
            title: "Observation masking",
            summary: """
                A one-turn masking window over three large reads. In later requests, older tool results are sent as \
                placeholders; the request inspector shows each rewritten message beside its original.
                """,
            category: .compaction,
            systemImage: "eye.slash",
            steps: steps
        )
    }()

    static let llmSummary: MockScenario = {
        let agent = GalleryFixtures.researchAgent(
            identity: AgentIdentity(id: "summarizing", name: "Summarizing agent"),
            compaction: .llmSummary(accumulateTurns: 2, tailTurns: 1, summarizerModel: "summarizer-small")
        )
        let questions = [
            ("Who wrote the tokenizer tests?", "git__log", #"{"path":"Tests","since":"30d"}"#),
            ("What does the grammar accept?", "files__read", #"{"path":"Sources/Parser/Grammar.swift"}"#),
            ("Where are quotes handled?", "search__code", #"{"query":"isQuoted"}"#),
            ("Do the tests pass?", "shell__test", #"{"filter":"TokenizerTests"}"#),
            ("What should I fix first?", "files__read", #"{"path":"Sources/Parser/Tokenizer.swift"}"#)
        ]
        let steps = questions.map { question, tool, arguments -> MockStep in
            .turn(agent, question, replies: [
                .calls(MockToolCall(tool, arguments)),
                .text("Answered \"\(question)\" from `\(tool)`.")
            ])
        }
        return MockScenario(
            id: "compaction.llm-summary",
            title: "LLM summary",
            summary: """
                Summarizes after two tool-calling turns, keeping one. Compaction requests to the summarizer model \
                appear among the requests, and folded entries stay in the conversation marked as summarized.
                """,
            category: .compaction,
            systemImage: "rectangle.compress.vertical",
            steps: steps
        )
    }()

    static let selfManaged: MockScenario = {
        let agent = GalleryFixtures.researchAgent(compaction: .selfManaged())
        return MockScenario(
            id: "compaction.self-managed",
            title: "Self-managed context",
            summary: """
                The agent archives a source file after reading it. Inspect the next request to see the pointer \
                and usage meter. A follow-up question brings the original file back through read_context_history.
                """,
            category: .compaction,
            systemImage: "archivebox",
            steps: [
                .turn(agent, "How does the tokenizer handle quoted strings?", replies: [
                    .calls(MockToolCall("files__read", #"{"path":"Sources/Parser/Tokenizer.swift"}"#)),
                    .tools(
                        [MockToolCall("archive_context", #"{"ids":["call_1"]}"#)],
                        text: "Quotes toggle a flag that suppresses splitting."
                    ),
                    .text("It keeps whitespace and punctuation inside quotes in the same token.")
                ]),
                .turn(agent, "What is the exact condition for splitting?", replies: [
                    .calls(MockToolCall("read_context_history", #"{"id":"call_1"}"#)),
                    .text("The check is `!isQuoted && (character.isWhitespace || character.isPunctuation)`.")
                ])
            ]
        )
    }()

    static let searchableHistory: MockScenario = {
        let agent = GalleryFixtures.researchAgent(
            identity: AgentIdentity(id: "searching", name: "Searching agent"),
            compaction: .searchableHistory(tailTurns: 1)
        )
        return MockScenario(
            id: "compaction.searchable-history",
            title: "Searchable history",
            summary: """
                Only the latest turn is sent. In the third turn the model finds an older tool result with \
                `search_context_history` and pages it in with `read_context_history`.
                """,
            category: .compaction,
            systemImage: "text.magnifyingglass",
            steps: [
                .turn(agent, "Show me the commit log for the parser.", replies: [
                    .calls(MockToolCall("git__log", #"{"path":"Sources/Parser","since":"30d"}"#)),
                    .text("Three commits; the latest keeps quoted strings whole.")
                ]),
                .turn(agent, "Thanks. Unrelated: what's in the README?", replies: [
                    .calls(MockToolCall("files__read", #"{"path":"README.md"}"#)),
                    .text("A one-line description pointing at Sources/Parser.")
                ]),
                .turn(agent, "What was the hash of the punctuation commit?", replies: [
                    .calls(MockToolCall("search_context_history", #"{"query":"punctuation"}"#)),
                    .calls(MockToolCall("read_context_history", #"{"entry":2}"#)),
                    .text("9a8b7c6, from the log I read earlier.")
                ])
            ]
        )
    }()
}
