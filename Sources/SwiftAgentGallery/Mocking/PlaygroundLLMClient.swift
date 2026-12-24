//
//  PlaygroundLLMClient.swift
//  SwiftAgentGallery
//
//  A pretend model for the chat playground. It picks a plan from a few
//  keywords in the person's message, makes that plan's tool calls one round
//  at a time, then answers from what the tools returned. Asking it to
//  simulate a failure fails once, so retrying can be tried.
//

import Foundation
import SwiftAgent

/// Answers playground messages with tool calls and Markdown replies, without a network.
actor PlaygroundLLMClient: AgentLLMClient {
    // MARK: - Nested types

    /// What the model does for one kind of message.
    struct Plan {
        /// Said alongside the first round of calls.
        var preamble: String?
        var rounds: [[MockToolCall]] = []
        /// Fails the first time this message is sent.
        var failsOnce = false
        /// The final reply, from the tool results as name and content.
        var answer: ([(name: String, content: String)]) -> String
    }

    // MARK: - Properties

    private let latency: Duration
    private var failedPrompts: Set<String> = []
    private var callCount = 0

    // MARK: - Init

    init(latency: Duration = .milliseconds(650)) {
        self.latency = latency
    }

    // MARK: - AgentLLMClient

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        if latency > .zero {
            try await Task.sleep(for: latency)
        }
        if request.metadata?.purpose == .compaction {
            let message = ChatMessage(role: "assistant", content: Self.summary)
            return ChatCompletionResponse(
                choices: [Choice(message: message, finish_reason: "stop")],
                usage: Self.usage(for: request, reply: message)
            )
        }
        let messages = request.messages
        let userIndex = messages.lastIndex { $0.role == "user" }
        let prompt = (userIndex.map { messages[$0].content ?? "" } ?? "").lowercased()
        let since = userIndex.map { Array(messages[($0 + 1)...]) } ?? []
        let roundsDone = since.filter { $0.role == "assistant" && !($0.tool_calls ?? []).isEmpty }.count
        let plan = Self.plan(for: prompt)

        if roundsDone == 0, plan.failsOnce, failedPrompts.insert(prompt).inserted {
            throw LLMError.api(503, "The demo endpoint is overloaded. Retry to get an answer.")
        }

        let message: ChatMessage
        if roundsDone < plan.rounds.count {
            let calls = plan.rounds[roundsDone].map { call -> ToolCall in
                callCount += 1
                return ToolCall(id: "play_\(callCount)", function: FunctionCall(name: call.name, arguments: call.arguments))
            }
            message = ChatMessage(role: "assistant", content: roundsDone == 0 ? plan.preamble : nil, tool_calls: calls)
        } else {
            let results = since.filter { $0.role == "tool" }.map { (name: $0.name ?? "", content: $0.content ?? "") }
            message = ChatMessage(role: "assistant", content: plan.answer(results))
        }
        return ChatCompletionResponse(
            choices: [Choice(message: message, finish_reason: message.tool_calls == nil ? "stop" : "tool_calls")],
            usage: Self.usage(for: request, reply: message)
        )
    }

    // MARK: - Plans

    static func plan(for prompt: String) -> Plan {
        if prompt.contains("delegate") || prompt.contains("helper") {
            return Plan(
                preamble: "Three separate parts, so I'll hand each to a helper.",
                rounds: [[MockToolCall(AgentDelegation.toolName, GalleryFixtures.delegatedTasks)]],
                answer: { _ in delegationAnswer }
            )
        }
        if prompt.contains("simulate") || prompt.contains("outage") {
            return Plan(failsOnce: true) { _ in
                """
                That worked on the second try. When a turn fails, the chat keeps your message: **Retry** sends it \
                again and **Edit** puts it back in the composer.
                """
            }
        }
        if prompt.contains("why") || prompt.contains("fix") || prompt.contains("failing") {
            return Plan(
                preamble: "Let me run the tests first.",
                rounds: [
                    [MockToolCall("shell__test", #"{"filter":"TokenizerTests"}"#)],
                    [MockToolCall("files__read", #"{"path":"Sources/Parser/Tokenizer.swift"}"#)]
                ],
                answer: { _ in whyAnswer }
            )
        }
        if prompt.contains("test") {
            return Plan(rounds: [[MockToolCall("shell__test", "{}")]], answer: { _ in testAnswer })
        }
        if prompt.contains("commit") || prompt.contains("change") || prompt.contains("history") {
            return Plan(
                rounds: [[MockToolCall("git__log", #"{"path":"Sources/Parser","since":"7d"}"#)]],
                answer: commitAnswer
            )
        }
        if prompt.contains("missing") || prompt.contains("lexer") {
            return Plan(
                rounds: [[MockToolCall("files__read", #"{"path":"Sources/Parser/Lexer.swift"}"#)]],
                answer: { _ in missingAnswer }
            )
        }
        if prompt.contains("read") || prompt.contains("tokenizer") || prompt.contains("file") {
            return Plan(
                preamble: "Reading the tokenizer and its tests.",
                rounds: [[
                    MockToolCall("files__read", #"{"path":"Sources/Parser/Tokenizer.swift"}"#),
                    MockToolCall("files__read", #"{"path":"Tests/ParserTests/TokenizerTests.swift"}"#)
                ]],
                answer: readAnswer
            )
        }
        return Plan { _ in helpAnswer }
    }

    // MARK: - Answers

    /// What it says when asked to summarize the conversation.
    private static let summary = """
        The person is exploring the swift-parser repository. The tokenizer, its tests and the commit log have been \
        read; testKeepsQuotedStrings fails because the closing quote is dropped.
        """

    static let helpAnswer = """
        I'm a demo agent on a scripted model, so I know a few tricks:

        - **"What changed recently?"** reads the commit log
        - **"Read the tokenizer"** reads two files at once
        - **"Why is a test failing?"** runs the tests, then reads the code
        - **"Open the lexer"** asks for a file that doesn't exist
        - **"Delegate a parser review"** gives three helpers a part each
        - **"Simulate an outage"** fails once, so you can retry

        Everything else is real: `AgentChatSession` runs each turn through `AgentLoop`. Turn on the inspector to see \
        the requests.
        """

    private static let whyAnswer = """
        `testKeepsQuotedStrings` fails: the closing quote is dropped from `"hi"`.

        In **Tokenizer.swift** the quote toggles `isQuoted` and is appended, but the punctuation check runs on the \
        *closing* quote too, because `isPunctuation` is true for `"`:

        ```swift
        } else if !isQuoted && (character.isWhitespace || character.isPunctuation) {
        ```

        Check for the quote first, and re-run `swift test --filter TokenizerTests`.
        """

    private static let delegationAnswer = """
        All three helpers are back:

        - The **tokenizer** keeps quoted strings whole with `isQuoted`
        - `1f2e3d4` is the commit that added that
        - `testKeepsQuotedStrings` **fails**: the closing quote is missing

        Open the line above to see what each one did.
        """

    private static let testAnswer = """
        The suite ran 2 tests and **1 failed**:

        - `testSplitsOnWhitespace` passed
        - `testKeepsQuotedStrings` failed: the closing quote is missing

        Ask me *why* and I'll read the tokenizer.
        """

    private static let missingAnswer = """
        I couldn't open **Lexer.swift**: there is no such file. Lexing lives in `Sources/Parser/Tokenizer.swift`. \
        Shall I read that instead?
        """

    private static func commitAnswer(_ results: [(name: String, content: String)]) -> String {
        let lines = (results.first?.content ?? "").split(separator: "\n").map { line -> String in
            let fields = line.components(separatedBy: "  ").filter { !$0.isEmpty }
            guard fields.count >= 3 else { return "- \(line)" }
            return "- `\(fields[0])` \(fields[2]) (\(fields[1]))"
        }
        return "\(lines.count) commits touched the parser this week:\n\n" + lines.joined(separator: "\n")
    }

    private static func readAnswer(_ results: [(name: String, content: String)]) -> String {
        let excerpt = (results.first?.content ?? "").split(separator: "\n").prefix(3).joined(separator: "\n")
        return """
            I read both files.

            - **Tokenizer.swift** splits on whitespace *and* punctuation, keeping quoted strings whole with `isQuoted`.
            - **TokenizerTests.swift** has two tests; one checks quoted strings.

            ```swift
            \(excerpt)
            ```
            """
    }

    // MARK: - Helpers

    private static func usage(for request: ChatCompletionRequest, reply: ChatMessage) -> Usage {
        let promptBytes = (try? JSONEncoder().encode(request.messages).count) ?? 0
        let replyBytes = (try? JSONEncoder().encode(reply).count) ?? 0
        let prompt = promptBytes / 4
        let completion = max(1, replyBytes / 4)
        return Usage(
            prompt_tokens: prompt,
            completion_tokens: completion,
            total_tokens: prompt + completion,
            cost: (Double(prompt) * 3 + Double(completion) * 15) / 1_000_000
        )
    }
}
