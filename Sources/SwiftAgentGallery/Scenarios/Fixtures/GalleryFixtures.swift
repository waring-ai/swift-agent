//
//  GalleryFixtures.swift
//  SwiftAgentGallery
//
//  The pieces scenarios share: a small fictional repository the tools read
//  from, the tools themselves, and the prompt sections most agents start
//  with. Everything is deterministic so a scenario looks the same each run.
//

import Foundation
import SwiftAgent

enum GalleryFixtures {
    // MARK: - Agents

    static let researcher = AgentIdentity(id: "researcher", name: "Research agent")

    /// A research agent with the shared prompt and every repository tool.
    static func researchAgent(
        identity: AgentIdentity = researcher,
        compaction: AgentCompactionStrategy = .archive()
    ) -> MockAgent {
        MockAgent(
            identity: identity,
            sections: [roleSection, memorySection(), nowSection],
            tools: repositoryTools,
            compaction: compaction
        )
    }

    // MARK: - Sections

    static let roleSection = ContextSection(
        id: "research.role",
        kind: .instructions,
        title: "Role",
        stability: .fixed,
        text: """
            You are a research agent working in the swift-parser repository. Answer from the repository, \
            citing files and commits. Prefer reading code over guessing; say so when you could not check something.
            """
    )

    static func memorySection(_ memories: [String] = defaultMemories) -> ContextSection {
        ContextSection(
            id: "research.memories",
            kind: .memory,
            title: "Memories",
            stability: .session,
            template: PromptTemplate(
                key: "research.memories",
                version: "3",
                text: "What you remember about {project}:\n{memories}"
            ),
            parameters: [
                .text("project", "swift-parser"),
                .list("memories", memories)
            ]
        )
    }

    static let nowSection = ContextSection(
        id: "research.now",
        kind: .state,
        title: "Now",
        stability: .turn,
        text: "Branch: parser-fixes. Open file: Sources/Parser/Tokenizer.swift."
    )

    static let defaultMemories = [
        "- Tokenizer rules live in Sources/Parser/Tokenizer.swift.",
        "- Tests use XCTest and run with `swift test`.",
        "- The team squashes commits before merging."
    ]

    // MARK: - Opened files

    /// A short conversation with a tool call, as if opened from a file.
    static let openedContext: OpenedContext = {
        let call = ToolCall(
            id: "c1",
            function: FunctionCall(name: "git__log", arguments: #"{"path":"Sources/Parser"}"#)
        )
        var context = AgentContext([roleSection, memorySection(), nowSection])
        context.append(
            ChatMessage(role: "user", content: "What changed in the parser last week?"),
            turnID: "turn-a",
            round: 1
        )
        context.append(ChatMessage(role: "assistant", tool_calls: [call]), turnID: "turn-a", round: 1)
        context.append(
            ChatMessage(role: "tool", content: commitLog, tool_call_id: call.id, name: "git__log"),
            turnID: "turn-a",
            round: 2
        )
        context.append(
            ChatMessage(role: "assistant", content: "Three commits: two tokenizer fixes and a new set of tests."),
            turnID: "turn-a",
            round: 2
        )
        return OpenedContext(name: "parser-review.json", context: context)
    }()

    // MARK: - Tools

    /// A `delegate` call's arguments: two helpers that read and one that may run the tests.
    static let delegatedTasks = #"""
        {"tasks":[
        {"title":"Read the tokenizer","instructions":"Read Sources/Parser/Tokenizer.swift and say how quotes are kept."},
        {"title":"Find the commit","instructions":"List the commits to Sources/Parser and say which touched quotes."},
        {"title":"Run the tests","instructions":"Run the tests and list what fails.","can_edit":true}
        ]}
        """#

    static let repositoryTools = [readFile, gitLog, searchCode, runTests]

    static let readFile = MockTool(
        "files__read",
        description: "Reads a file from the repository.",
        parameters: ["path": "string"]
    ) { arguments in
        guard let path = arguments["path"]?.stringValue else {
            throw MockTool.Failure("Missing required argument 'path'.")
        }
        guard let contents = files[path] else {
            throw MockTool.Failure("No such file: \(path)")
        }
        return contents
    }

    static let gitLog = MockTool(
        "git__log",
        description: "Lists commits that touched a path.",
        parameters: ["path": "string", "since": "string"],
        output: commitLog
    )

    static let searchCode = MockTool(
        "search__code",
        description: "Searches the repository's code for a phrase.",
        parameters: ["query": "string"]
    ) { arguments in
        let query = arguments["query"]?.stringValue ?? ""
        let hits = files.keys.sorted().filter { files[$0]?.localizedCaseInsensitiveContains(query) == true }
        guard !hits.isEmpty else { return "No matches for \"\(query)\"." }
        return hits.map { "\($0): matches \"\(query)\"" }.joined(separator: "\n")
    }

    static let renderChart = MockTool.returning(
        "charts__render",
        description: "Renders a metric's weekly history as a chart image.",
        parameters: ["metric": "string"]
    ) { arguments in
        guard arguments["metric"]?.stringValue == "coverage" else {
            throw MockTool.Failure("Unknown metric. Known metrics: coverage.")
        }
        return .image(
            .data(GalleryImages.coverageChart, mimeType: "image/png", name: "coverage.png"),
            caption: "Weekly test coverage for swift-parser, last five weeks."
        )
    }

    /// Code Mode's script tool, answered with the summary a run of `codeModeScript` gives.
    static let runOCaml = MockTool(
        "run_ocaml",
        description: "Run an OCaml script that calls tools and get back what it printed.",
        parameters: ["code": "string"],
        isReadOnly: false,
        output: """
            run r-3fa2c1 · ok · 0.84 s · 4 tool calls
            --- stdout ---
            testKeepsQuotedStrings: failed (closing quote dropped)
            testEscapedQuotes: passed
            --- calls ---
            #1 search__code 112 ms ok
            #2-3 Portal.all [files__read ×2] 64 ms ok
            #4 shell__test 512 ms ok
            Details: inspect_run {"run_id":"r-3fa2c1"}
            """
    )

    static let codeModeScript = """
        open Yojson.Safe.Util

        let tests =
          Search.code ~query:"Quoted" () |> member "matches" |> to_list
          |> List.map (fun m -> m |> member "path" |> to_string)

        let sources = Portal.all (List.map (fun path -> ("files__read", `Assoc [("path", `String path)])) tests)

        let () =
          let run = Shell.test ~filter:"TokenizerTests" () |> member "results" |> to_list in
          List.iter (fun r -> Printf.printf "%s: %s\\n" (r |> member "name" |> to_string) (r |> member "outcome" |> to_string)) run
        """

    static var codeModeScriptArguments: String {
        let arguments: JSONValue = .object(["code": .string(codeModeScript)])
        return (try? String(decoding: JSONEncoder().encode(arguments), as: UTF8.self)) ?? "{}"
    }

    static let runTests = MockTool(
        "shell__test",
        description: "Runs the test suite, optionally filtered.",
        parameters: ["filter": "string"],
        isReadOnly: false,
        output: """
            Test Suite 'TokenizerTests' started.
            Test Case 'testSplitsOnWhitespace' passed (0.002 seconds).
            Test Case 'testKeepsQuotedStrings' failed (0.004 seconds).
              XCTAssertEqual failed: ("[\"say\", \"\\\"hi\"]") is not equal to ("[\"say\", \"\\\"hi\\\"\"]")
            Test Suite 'TokenizerTests' failed. Executed 2 tests, with 1 failure.
            """
    )

    // MARK: - Repository

    static let files: [String: String] = [
        "Sources/Parser/Tokenizer.swift": tokenizerSource,
        "Tests/ParserTests/TokenizerTests.swift": tokenizerTests,
        "Sources/Parser/Grammar.swift": grammarSource,
        "README.md": "# swift-parser\n\nA small expression parser. See Sources/Parser for the tokenizer and grammar."
    ]

    static let tokenizerSource = """
        struct Tokenizer {
            /// Splits `text` into tokens on whitespace and punctuation, keeping quoted strings whole.
            func tokens(in text: String) -> [Token] {
                var tokens: [Token] = []
                var current = ""
                var isQuoted = false
                for character in text {
                    if character == "\\"" {
                        isQuoted.toggle()
                        current.append(character)
                    } else if !isQuoted && (character.isWhitespace || character.isPunctuation) {
                        if !current.isEmpty { tokens.append(Token(current)) }
                        current = ""
                    } else {
                        current.append(character)
                    }
                }
                if !current.isEmpty { tokens.append(Token(current)) }
                return tokens
            }
        }
        """

    static let tokenizerTests = """
        final class TokenizerTests: XCTestCase {
            func testSplitsOnWhitespace() {
                XCTAssertEqual(Tokenizer().tokens(in: "a b").map(\\.text), ["a", "b"])
            }

            func testKeepsQuotedStrings() {
                XCTAssertEqual(Tokenizer().tokens(in: #"say "hi""#).map(\\.text), ["say", #""hi""#])
            }
        }
        """

    static let grammarSource = String(
        repeating: "// Grammar rule: expression := term (('+' | '-') term)*\n",
        count: 30
    )

    static let commitLog = """
        1f2e3d4  2026-11-30  Keep quoted strings whole in the tokenizer
        9a8b7c6  2026-11-28  Split tokens on punctuation as well as whitespace
        5d4c3b2  2026-11-27  Add Tokenizer tests for whitespace splitting
        """
}
