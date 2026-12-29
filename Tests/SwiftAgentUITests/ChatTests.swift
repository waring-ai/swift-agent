import SwiftAgent
@testable import SwiftAgentUI
import UniformTypeIdentifiers
import XCTest

final class ChatTimelineTests: XCTestCase {
    func testToolResultsBecomeOutcomesAndRoundsWithoutTextMerge() {
        let entries = [
            entry("u", ChatMessage(role: "user", content: "Read both")),
            entry("a1", ChatMessage(role: "assistant", content: "Reading both.", tool_calls: [
                call("c1", "files__read", #"{"path":"A.swift"}"#),
                call("c2", "files__read", #"{"path":"B.swift"}"#)
            ])),
            entry("r1", ChatMessage(role: "tool", content: "struct A {}", tool_call_id: "c1", name: "files__read")),
            entry("r2", ChatMessage(role: "tool", content: "ERROR: No such file", tool_call_id: "c2", name: "files__read")),
            entry("a2", ChatMessage(role: "assistant", tool_calls: [call("c3", "git__log", "{}")])),
            entry("r3", ChatMessage(role: "tool", content: "1f2e3d4 Fix", tool_call_id: "c3", name: "git__log")),
            entry("a3", ChatMessage(role: "assistant", content: "Done."))
        ]

        let items = ChatTimelineItem.items(in: entries)

        XCTAssertEqual(items.map(\.id), ["u", "a1", "a1.tools", "a3"])
        guard case .tools(let steps) = items[2].content else { return XCTFail("expected tools") }
        XCTAssertEqual(steps.map(\.id), ["c1", "c2", "c3"])
        XCTAssertEqual(steps.map(\.state), [.succeeded, .failed, .succeeded])
        XCTAssertEqual(steps[0].result, "struct A {}")
        XCTAssertEqual(items[3].content, .assistant(text: "Done."))
    }

    func testToolResultAttachmentsReachTheirSteps() {
        let image = ChatAttachment.data(Data([1]), mimeType: "image/png", name: "chart.png")
        let entries = [
            entry("a1", ChatMessage(role: "assistant", tool_calls: [call("c1", "charts__render", "{}")])),
            entry("r1", ChatMessage(role: "tool", parts: [.image(image)], tool_call_id: "c1", name: "charts__render"))
        ]

        let items = ChatTimelineItem.items(in: entries)

        guard case .tools(let steps) = items.first?.content else { return XCTFail("expected tools") }
        XCTAssertEqual(steps.first?.attachments, [image])
        XCTAssertEqual(steps.first?.result, "")
        XCTAssertEqual(steps.first?.contextSize(in: .characters), "charts__render{}".count)
        XCTAssertEqual(steps.first?.state, .succeeded)
    }

    func testFoldedEntriesStayAndSummariesAndUpdatesBecomeNotices() {
        let items = ChatTimelineItem.items(in: InspectorSamples.context)

        XCTAssertEqual(items.first?.content, .user(text: "What changed in the parser last week?", attachments: []))
        XCTAssertEqual(items.first?.isFolded, true)
        let summary = items.first { if case .summary = $0.content { return true } else { return false } }
        guard case .summary(let text, let folded)? = summary?.content else { return XCTFail("expected a summary") }
        XCTAssertFalse(text.contains(LLMSummaryCompactor.checkpointHeader))
        XCTAssertEqual(folded, 4)
        XCTAssertTrue(items.contains { $0.content == .notice(title: "Branch rebased", text: "[Update] The branch was rebased onto main.") })
        let attachments = items.compactMap { item -> [ChatAttachment]? in
            if case .user(_, let attachments) = item.content, !attachments.isEmpty { return attachments }
            return nil
        }
        XCTAssertEqual(attachments.first?.first?.name, "failure.png")
    }

    func testLiveToolSizeUsesTheFullTextAndTheSelectedMeasure() {
        let start = ToolCallStart(callID: "a", name: "read", arguments: .object(["path": .string("å/b")]))
        var step = ChatToolStep(start)
        let input = #"{"path":"å/b"}"#
        XCTAssertEqual(step.contextSize(in: .utf8Bytes), "read".utf8.count + input.utf8.count)

        let text = String(repeating: "first  line\nsecond 🪴\n", count: 40)
        step.finish(with: ToolCallTrace(
            id: start.id,
            name: "read",
            argsSummary: "",
            resultSummary: "first line…",
            result: text,
            ms: "0.1s"
        ))

        let message = ChatMessage(role: "assistant", tool_calls: [call("a", "read", input)])
        let reply = ChatMessage(role: "tool", content: text, tool_call_id: "a")
        XCTAssertEqual(step.result, text)
        XCTAssertEqual(step.state, .succeeded)
        for measure in [ContextMeasure.utf8Bytes, .characters, .tokens] {
            XCTAssertEqual(step.contextSize(in: measure), measure.size(of: message) + measure.size(of: reply))
        }
    }

    func testLiveStepFallsBackToSummaryForLegacyAndAttachmentOnlyTraces() {
        var step = ChatToolStep(id: "a", name: "read")
        var trace = ToolCallTrace(name: "read", argsSummary: "", resultSummary: "ERROR: Failed", ms: "0.1s")
        step.finish(with: trace)
        XCTAssertEqual(step.result, "ERROR: Failed")
        XCTAssertEqual(step.state, .failed)

        trace.result = ""
        trace.resultSummary = "[image: chart.png]"
        step.finish(with: trace)
        XCTAssertEqual(step.result, "[image: chart.png]")
        XCTAssertEqual(step.state, .succeeded)
    }

    func testStepTitleSourceAndSubject() {
        let read = ChatToolStep(id: "1", name: "files__read", arguments: .object(["path": .string("A.swift")]))
        XCTAssertEqual(read.title, "Read")
        XCTAssertEqual(read.source, "files")
        XCTAssertEqual(read.subject, "A.swift")

        let search = ChatToolStep(id: "2", name: "search_context_history",
                                  arguments: .object(["limit": .int(3), "needle": .string("quote")]))
        XCTAssertEqual(search.title, "Search context history")
        XCTAssertNil(search.source)
        XCTAssertEqual(search.subject, "quote")
    }

    func testScriptStepsShowTheirFirstStatement() {
        let code = "(* Find crashes *)\nopen Yojson.Safe.Util\n\nlet issues = Github.search_issues ~query:\"crash\" ()\n"
        let run = ChatToolStep(id: "1", name: "run_ocaml",
                               arguments: .object(["code": .string(code), "timeout_seconds": .int(30)]))
        XCTAssertEqual(run.title, "Run OCaml")
        XCTAssertEqual(run.script, code)
        XCTAssertEqual(run.subject, "let issues = Github.search_issues ~query:\"crash\" ()")

        let prefixed = ChatToolStep(id: "2", name: "portal__run_ocaml", arguments: .object(["code": .string("  ")]))
        XCTAssertEqual(prefixed.title, "Run OCaml")
        XCTAssertNil(prefixed.script)
    }

    func testMarkdownSplitsFencedCodeAndRewritesBullets() {
        let blocks = ChatMarkdown.blocks(in: "Intro\n\n```swift\nlet a = 1\n```\n- one\n```\nopen")

        XCTAssertEqual(blocks, [
            .prose("Intro"),
            .code("let a = 1", language: "swift"),
            .prose("- one"),
            .code("open", language: nil)
        ])
        XCTAssertEqual(String(ChatMarkdown.attributed("- **one**").characters), "• one")
    }

    private func entry(_ id: String, _ message: ChatMessage) -> ContextEntry {
        ContextEntry(id: id, message: message, turnID: "t", round: 1)
    }

    private func call(_ id: String, _ name: String, _ arguments: String) -> ToolCall {
        ToolCall(id: id, function: FunctionCall(name: name, arguments: arguments))
    }
}

@MainActor
final class AgentChatSessionTests: XCTestCase {
    func testSendingAddsTheTurnAndClearsThePrompt() async {
        let session = AgentChatSession(turn: Self.reply("Hello."))

        XCTAssertTrue(session.send("  Hi  "))
        XCTAssertEqual(session.status, .working)
        XCTAssertFalse(session.send("Again"), "a second message waits for the running turn")
        await session.waitUntilIdle()

        XCTAssertEqual(session.status, .idle)
        XCTAssertNil(session.pendingPrompt)
        XCTAssertEqual(session.timeline.map(\.content), [
            .user(text: "Hi", attachments: []),
            .assistant(text: "Hello.")
        ])
    }

    func testFailureKeepsThePromptAndRetrySendsItOnce() async {
        let attempts = Attempts()
        let session = AgentChatSession { context, prompt, observer in
            if await attempts.next() == 1 {
                throw LLMError.api(503, "Overloaded")
            }
            return try await Self.reply("Second time.")(context, prompt, observer)
        }

        session.send("Hi")
        await session.waitUntilIdle()
        guard case .failed(let message) = session.status else { return XCTFail("expected a failure") }
        XCTAssertTrue(message.contains("503"))
        XCTAssertEqual(session.pendingPrompt, [.text("Hi")])
        XCTAssertTrue(session.context.entries.isEmpty)
        XCTAssertEqual(session.timeline.last?.content, .user(text: "Hi", attachments: []))

        session.retry()
        await session.waitUntilIdle()
        XCTAssertEqual(session.status, .idle)
        XCTAssertEqual(session.context.entries.filter { $0.kind == .user }.count, 1)
    }

    func testDiscardingReturnsThePromptToEdit() async {
        let session = AgentChatSession { _, _, _ in throw LLMError.badResponse("") }
        session.send("Draft", attachments: [.file(.reference("f1", name: "notes.txt"))])
        await session.waitUntilIdle()

        let prompt = session.discardPendingPrompt()

        XCTAssertEqual(prompt?.count, 2)
        XCTAssertEqual(session.status, .idle)
        XCTAssertNil(session.pendingPrompt)
    }

    func testStopLeavesTheConversationAndKeepsThePrompt() async {
        let session = AgentChatSession { _, _, _ in
            try await Task.sleep(for: .seconds(30))
            throw LLMError.badResponse("unreachable")
        }
        session.send("Slow")
        session.stop()
        XCTAssertEqual(session.status, .stopped)
        await session.waitUntilIdle()

        XCTAssertEqual(session.status, .stopped)
        XCTAssertEqual(session.pendingPrompt, [.text("Slow")])
        XCTAssertTrue(session.context.entries.isEmpty)
    }

    func testAFailureAfterToolsKeepsTheirWorkAndRetryCarriesOn() async {
        let attempts = Attempts()
        let session = AgentChatSession { context, prompt, observer in
            if await attempts.next() == 1 {
                await observer.onContextUpdate?(Self.afterOneTool(context, prompt))
                throw LLMError.api(503, "Overloaded")
            }
            XCTAssertEqual(prompt, [], "the prompt is already in the conversation")
            var context = context
            context.append(ChatMessage(role: "assistant", content: "Done."))
            return AgentTurnResult(reply: "Done.", messages: context.history, toolCalls: [], spend: .zero,
                                   durationMs: "0.0s", context: context)
        }

        session.send("Write it")
        await session.waitUntilIdle()
        guard case .failed = session.status else { return XCTFail("expected a failure") }
        XCTAssertEqual(session.pendingPrompt, [.text("Write it")])
        XCTAssertEqual(session.context.entries.map(\.kind), [.user, .assistant, .toolResult])
        XCTAssertEqual(session.timeline.count, 2, "the prompt shows once, then its tool call")

        session.retry()
        await session.waitUntilIdle()
        XCTAssertEqual(session.status, .idle)
        XCTAssertNil(session.pendingPrompt)
        XCTAssertEqual(session.timeline.last?.content, .assistant(text: "Done."))
        XCTAssertEqual(session.context.entries.filter { $0.kind == .user }.count, 1)
    }

    func testAStoppedTurnMayStillReportWhatItsToolsDid() async {
        let session = AgentChatSession { context, prompt, observer in
            try? await Task.sleep(for: .seconds(30))
            await observer.onContextUpdate?(Self.afterOneTool(context, prompt))
            throw CancellationError()
        }
        session.send("Write it")
        session.stop()
        XCTAssertTrue(session.context.entries.isEmpty)
        await session.waitUntilIdle()

        XCTAssertEqual(session.status, .stopped)
        XCTAssertEqual(session.context.entries.map(\.kind), [.user, .assistant, .toolResult])
        XCTAssertEqual(session.discardPendingPrompt(), [.text("Write it")])
    }

    func testResettingIgnoresWhatAStoppedTurnReports() async {
        let session = AgentChatSession { context, prompt, observer in
            try? await Task.sleep(for: .seconds(30))
            await observer.onContextUpdate?(Self.afterOneTool(context, prompt))
            throw CancellationError()
        }
        session.send("Write it")
        session.reset()
        await session.waitUntilIdle()

        XCTAssertTrue(session.context.entries.isEmpty)
    }

    func testToolCallsShowWhileTheTurnRuns() async {
        let holder = SessionHolder()
        let session = AgentChatSession { context, prompt, observer in
            let start = ToolCallStart(callID: "c1", name: "files__read", arguments: .object(["path": .string("A.swift")]))
            await observer.onToolCallStarted?(start)
            let running = await holder.session?.activeSteps
            await observer.onToolCallComplete?(ToolCallTrace(
                id: start.id, name: "read", argsSummary: "", resultSummary: "ERROR: No such file", ms: "0.1s"
            ))
            let finished = await holder.session?.activeSteps
            await holder.record(running: running, finished: finished)
            _ = await observer.onSpend?(Spend(promptTokens: 10, completionTokens: 2, totalTokens: 12, usd: 0.5, calls: 1))
            return try await Self.reply("Done.")(context, prompt, observer)
        }
        holder.session = session

        session.send("Read A")
        await session.waitUntilIdle()

        XCTAssertEqual(holder.running?.map(\.state), [.running])
        XCTAssertEqual(holder.running?.first?.subject, "A.swift")
        XCTAssertEqual(holder.finished?.map(\.state), [.failed])
        XCTAssertEqual(holder.finished?.first?.duration, "0.1s")
        XCTAssertTrue(session.activeSteps.isEmpty)
        XCTAssertEqual(session.spend.usd, 0.5)
    }

    func testHelpersShowWhileTheyWork() async {
        let holder = SessionHolder()
        let helper = DelegatedRun(agent: AgentIdentity(id: "h1", name: "Helper 1"), title: "Read A")
        let session = AgentChatSession { context, prompt, observer in
            let start = ToolCallStart(callID: "c1", name: "delegate", arguments: .object([:]))
            let read = ToolCallStart(callID: "c2", name: "read", arguments: .object(["path": .string("A.swift")]))
            await observer.onToolCallStarted?(start)
            await observer.onDelegation?(start.id, .started([helper]))
            await observer.onDelegation?(start.id, .toolStarted(run: "h1", read))
            let running = await holder.session?.activeSteps
            await observer.onDelegation?(start.id, .toolCompleted(run: "h1", ToolCallTrace(
                id: read.id, name: "read", argsSummary: "", resultSummary: "struct A {}", ms: "0.1s"
            )))
            var done = helper
            done.outcome = .finished
            done.toolCalls = 1
            await observer.onDelegation?(start.id, .finished(done))
            await holder.record(running: running, finished: await holder.session?.activeSteps)
            return try await Self.reply("Done.")(context, prompt, observer)
        }
        holder.session = session

        session.send("Read A")
        await session.waitUntilIdle()

        let running = holder.running?.first
        XCTAssertEqual(running?.title, "Delegated 1 task")
        XCTAssertEqual(running?.helpers.first?.currentStep?.subject, "A.swift")
        let finished = holder.finished?.first?.helpers.first
        XCTAssertEqual(finished?.state, .succeeded)
        XCTAssertNil(finished?.currentStep)
        XCTAssertEqual(finished?.steps.map(\.state), [.succeeded])
    }

    // MARK: - Context usage

    func testUsageIsKnownBeforeTheFirstTurnWhenTheCompactionIs() {
        let compaction = AgentCompactionStrategy.archive(tokenThreshold: 100)
        let context = AgentContext(history: [ChatMessage(role: "user", content: String(repeating: "x", count: 200))])
        let session = AgentChatSession(context: context, compaction: compaction, turn: Self.reply("Hi."))
        XCTAssertEqual(session.contextUsage?.percent, 50)

        session.reset()
        XCTAssertEqual(session.contextUsage?.percent, 0)
        XCTAssertNil(AgentChatSession(context: context, turn: Self.reply("Hi.")).contextUsage)
    }

    func testUsageFollowsTheTurnWithoutTheSessionKnowingItsCompaction() async {
        let holder = UsageHolder()
        let session = AgentChatSession { context, prompt, observer in
            await observer.onContextUsage?(Self.usage(40))
            await holder.note()
            await observer.onContextUsage?(Self.usage(60))
            return try await Self.reply("Done.")(context, prompt, observer)
        }
        holder.session = session
        session.send("Go")
        await session.waitUntilIdle()

        XCTAssertEqual(holder.seen, [40])
        XCTAssertEqual(session.contextUsage?.percent, 60)
    }

    func testAFailedTurnGoesBackToTheUsageOfTheConversationItLeaves() async {
        let attempts = Attempts()
        let session = AgentChatSession { context, prompt, observer in
            switch await attempts.next() {
            case 1:
                await observer.onContextUsage?(Self.usage(20))
                return try await Self.reply("One.")(context, prompt, observer)
            case 2:
                await observer.onContextUsage?(Self.usage(30))
                throw LLMError.api(503, "Overloaded")
            default:
                await observer.onContextUsage?(Self.usage(45))
                await observer.onContextUpdate?(Self.afterOneTool(context, prompt))
                await observer.onContextUsage?(Self.usage(50))
                throw LLMError.api(503, "Overloaded")
            }
        }
        session.send("First")
        await session.waitUntilIdle()
        XCTAssertEqual(session.contextUsage?.percent, 20)

        session.send("Second")
        await session.waitUntilIdle()
        XCTAssertEqual(session.contextUsage?.percent, 20, "the failed turn left nothing in the conversation")

        session.retry()
        await session.waitUntilIdle()
        XCTAssertEqual(session.contextUsage?.percent, 45, "its tools' work was kept")
    }

    func testAStoppedTurnsUsageCountsOnlyWithTheWorkItReports() async {
        let session = AgentChatSession { context, prompt, observer in
            try? await Task.sleep(for: .seconds(30))
            await observer.onContextUsage?(Self.usage(70))
            await observer.onContextUpdate?(Self.afterOneTool(context, prompt))
            await observer.onContextUsage?(Self.usage(90))
            throw CancellationError()
        }
        session.send("Write it")
        session.stop()
        XCTAssertNil(session.contextUsage)
        await session.waitUntilIdle()

        XCTAssertEqual(session.contextUsage?.percent, 70)
    }

    // MARK: - Helpers

    nonisolated static func usage(_ percent: Int) -> ContextUsage {
        ContextUsage(used: percent, limit: 100, unit: .tokens)
    }

    /// `context` once a turn for `prompt` has run one tool.
    nonisolated static func afterOneTool(_ context: AgentContext, _ prompt: [ChatContentPart]) -> AgentContext {
        var context = context
        let call = ToolCall(id: "c1", function: FunctionCall(name: "write", arguments: "{}"))
        context.append(ChatMessage(role: "user", parts: prompt))
        context.append(ChatMessage(role: "assistant", tool_calls: [call]))
        context.append(ChatMessage(role: "tool", content: "written", tool_call_id: "c1", name: "write"))
        return context
    }

    /// A turn that adds the prompt and `text` as the reply.
    nonisolated static func reply(_ text: String) -> AgentChatSession.Turn {
        { context, prompt, _ in
            var context = context
            context.append(ChatMessage(role: "user", parts: prompt), turnID: "t", round: 1)
            context.append(ChatMessage(role: "assistant", content: text), turnID: "t", round: 1)
            return AgentTurnResult(reply: text, messages: context.history, toolCalls: [], spend: .zero,
                                   durationMs: "0.0s", context: context)
        }
    }
}

private actor Attempts {
    private var count = 0

    func next() -> Int {
        count += 1
        return count
    }
}

@MainActor
private final class UsageHolder {
    var session: AgentChatSession?
    private(set) var seen: [Int?] = []

    func note() {
        seen.append(session?.contextUsage?.percent)
    }
}

@MainActor
private final class SessionHolder {
    var session: AgentChatSession?
    private(set) var running: [ChatToolStep]?
    private(set) var finished: [ChatToolStep]?

    func record(running: [ChatToolStep]?, finished: [ChatToolStep]?) {
        self.running = running
        self.finished = finished
    }
}

final class ChatComposerImportTests: XCTestCase {
    func testFoldersCanBeChosenOnlyWithAWorkspace() {
        XCTAssertEqual(ChatComposer.importableTypes(hasWorkspace: true), [.item, .folder])
        XCTAssertEqual(ChatComposer.importableTypes(hasWorkspace: false), [.item])
    }
}
