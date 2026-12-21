//
//  ToolScenarios.swift
//  SwiftAgentGallery
//
//  Turns that call tools: a research turn over several rounds, read-only
//  calls running together, calls that fail in each way a tool call can, a
//  tool that returns an image, and skills loaded on demand.
//

import SwiftAgent

extension MockScenario {
    static let repositoryResearch: MockScenario = {
        let agent = GalleryFixtures.researchAgent()
        return MockScenario(
            id: "tools.repository-research",
            title: "Repository research",
            summary: """
                Two turns, each over several rounds of tool calls. Every round is its own request; the conversation \
                tab groups a turn's rounds and pairs each call with its result.
                """,
            category: .tools,
            systemImage: "magnifyingglass",
            steps: [
                .turn(agent, "What changed in the tokenizer last week, and why?", replies: [
                    .calls(MockToolCall("git__log", #"{"path":"Sources/Parser","since":"7d"}"#)),
                    .tools(
                        [MockToolCall("files__read", #"{"path":"Sources/Parser/Tokenizer.swift"}"#)],
                        text: "Three commits. Reading the tokenizer as it is now."
                    ),
                    .text("""
                        Three commits (1f2e3d4, 9a8b7c6, 5d4c3b2). The tokenizer now splits on punctuation as well as \
                        whitespace, and keeps quoted strings whole by toggling `isQuoted` on each quote.
                        """)
                ]),
                .turn(agent, "Is the quoted-string change tested?", replies: [
                    .calls(MockToolCall("search__code", #"{"query":"Quoted"}"#)),
                    .calls(MockToolCall("files__read", #"{"path":"Tests/ParserTests/TokenizerTests.swift"}"#)),
                    .calls(MockToolCall("shell__test", #"{"filter":"TokenizerTests"}"#)),
                    .text("""
                        It is, by `testKeepsQuotedStrings`, and that test fails: the closing quote is dropped \
                        because it is appended after `isQuoted` flips back.
                        """)
                ])
            ]
        )
    }()

    static let parallelReads: MockScenario = {
        var agent = GalleryFixtures.researchAgent(identity: AgentIdentity(id: "parallel", name: "Parallel agent"))
        agent.maxConcurrentToolCalls = 4
        return MockScenario(
            id: "tools.parallel-reads",
            title: "Parallel reads",
            summary: """
                One round with four calls. The three read-only reads run together; the test run changes things, so \
                it runs alone after them. Results still reach the conversation in the order the model made the calls.
                """,
            category: .tools,
            systemImage: "square.stack.3d.down.right",
            steps: [
                .turn(agent, "Read the tokenizer, its tests and the grammar, then run the tests.", replies: [
                    .tools([
                        MockToolCall("files__read", #"{"path":"Sources/Parser/Tokenizer.swift"}"#),
                        MockToolCall("files__read", #"{"path":"Tests/ParserTests/TokenizerTests.swift"}"#),
                        MockToolCall("files__read", #"{"path":"Sources/Parser/Grammar.swift"}"#),
                        MockToolCall("shell__test", #"{"filter":"TokenizerTests"}"#)
                    ], text: "Reading all three at once, then running the suite."),
                    .text("All three read; one tokenizer test fails on the closing quote.")
                ])
            ]
        )
    }()

    static let toolErrors: MockScenario = {
        let agent = GalleryFixtures.researchAgent(identity: AgentIdentity(id: "errors", name: "Unlucky agent"))
        return MockScenario(
            id: "tools.errors",
            title: "Tool errors",
            summary: """
                Calls that go wrong: a tool that throws, arguments that are not JSON, and a tool that does not exist. \
                Each comes back to the model as a result it can read, and the turn carries on.
                """,
            category: .tools,
            systemImage: "exclamationmark.triangle",
            steps: [
                .turn(agent, "Open the lexer and deploy the fix.", replies: [
                    .calls(MockToolCall("files__read", #"{"path":"Sources/Parser/Lexer.swift"}"#)),
                    .calls(MockToolCall("files__read", #"{"path": "Sources/Parser/Tok"#)),
                    .calls(MockToolCall("deploy__now", #"{"environment":"production"}"#)),
                    .text("""
                        There is no Lexer.swift (the tokenizer is Tokenizer.swift), my second call was malformed, and \
                        I have no deploy tool. Nothing was changed.
                        """)
                ])
            ]
        )
    }()

    static let imageResults: MockScenario = {
        var agent = GalleryFixtures.researchAgent(identity: AgentIdentity(id: "charting", name: "Charting agent"))
        agent.tools.append(GalleryFixtures.renderChart)
        return MockScenario(
            id: "tools.image-results",
            title: "Image results",
            summary: """
                A tool that returns a chart as a PNG with a caption. The image goes back to the model as part of the \
                tool result, and the chat shows it in the call's output.
                """,
            category: .tools,
            systemImage: "chart.bar.xaxis",
            steps: [
                .turn(agent, "How has test coverage moved this month?", replies: [
                    .calls(MockToolCall("charts__render", #"{"metric":"coverage"}"#)),
                    .text("""
                        Coverage rose from 61% to 78% over five weeks. The biggest step, eight points, came the week \
                        5d4c3b2 added the tokenizer tests.
                        """)
                ])
            ]
        )
    }()

    static let skills: MockScenario = {
        var agent = GalleryFixtures.researchAgent(identity: AgentIdentity(id: "skilled", name: "Skilled agent"))
        agent.skills = [
            AgentSkill(
                id: "git-history",
                name: "Reading history",
                description: "Find why code changed, from commits and blame.",
                instructions: """
                    # Reading history
                    1. Start from `git__log` on the narrowest path.
                    2. Read the commit's diff before its message; messages drift.
                    3. Cite the short hash with every claim.
                    """
            ),
            AgentSkill(
                id: "test-triage",
                name: "Triaging tests",
                description: "Decide whether a failing test or the code is wrong.",
                instructions: "# Triaging tests\nRead the test's intent first, then the assertion, then the code."
            )
        ]
        return MockScenario(
            id: "tools.skills",
            title: "Skills",
            summary: """
                The skills catalogue appears in the prompt; the model loads one with `load_skill`. In the second \
                turn the skill's instructions are still in the conversation, so loading it again returns a pointer \
                instead of repeating them.
                """,
            category: .tools,
            systemImage: "graduationcap",
            steps: [
                .turn(agent, "Why was punctuation splitting added?", replies: [
                    .calls(MockToolCall(AgentSkill.loadToolName, #"{"skill":"git-history"}"#)),
                    .calls(MockToolCall("git__log", #"{"path":"Sources/Parser/Tokenizer.swift","since":"30d"}"#)),
                    .text("9a8b7c6 added it so that `a,b` tokenizes as two tokens, as the grammar expects.")
                ]),
                .turn(agent, "And who added quoted strings?", replies: [
                    .calls(MockToolCall(AgentSkill.loadToolName, #"{"skill":"git-history"}"#)),
                    .text("1f2e3d4, the most recent commit to the tokenizer.")
                ])
            ]
        )
    }()

    static let codeMode: MockScenario = {
        var agent = GalleryFixtures.researchAgent(identity: AgentIdentity(id: "scripting", name: "Scripting agent"))
        agent.tools = [GalleryFixtures.runOCaml]
        return MockScenario(
            id: "tools.code-mode",
            title: "Code Mode",
            summary: """
                An agent with Code Mode (SwiftAgentCodeMode) gets one OCaml script tool in place of its repository \
                tools. One script searches, reads three files at once and prints only the answer. The chat shows the \
                script's first line and opens into the whole script. The gallery answers with a canned run summary.
                """,
            category: .tools,
            systemImage: "curlybraces",
            steps: [
                .turn(agent, "Which tokenizer tests mention quotes, and do they pass?", replies: [
                    .calls(MockToolCall("run_ocaml", GalleryFixtures.codeModeScriptArguments)),
                    .text("""
                        Two tests mention quotes. `testKeepsQuotedStrings` fails: the closing quote is dropped. \
                        `testEscapedQuotes` passes.
                        """)
                ])
            ]
        )
    }()
}
