import SwiftAgent
@testable import SwiftAgentGallery
import SwiftAgentUI
import XCTest

@MainActor
final class ChatPlaygroundTests: XCTestCase {
    func testEverySuggestionGetsAnAnswerOtherThanHelp() async {
        for suggestion in ChatPlayground.suggestions {
            let session = ChatPlayground(latency: .zero).session
            session.send(suggestion)
            await session.waitUntilIdle()
            if case .failed = session.status {
                session.retry()
                await session.waitUntilIdle()
            }

            XCTAssertEqual(session.status, .idle, suggestion)
            guard case .assistant(let text)? = session.timeline.last?.content else {
                XCTFail("no answer to \(suggestion)")
                continue
            }
            XCTAssertNotEqual(text, PlaygroundLLMClient.helpAnswer, suggestion)
        }
    }

    func testAnOutageFailsOnceAndKeepsThePrompt() async {
        let session = ChatPlayground(latency: .zero).session
        session.send("Simulate an outage")
        await session.waitUntilIdle()

        guard case .failed(let message) = session.status else { return XCTFail("expected a failure") }
        XCTAssertTrue(message.contains("503"))
        XCTAssertEqual(session.pendingPrompt, [.text("Simulate an outage")])
    }

    func testAskingFillsTheContextUntilItCompacts() async {
        let playground = ChatPlayground(latency: .zero)
        var percents = [playground.session.contextUsage?.percent ?? -1]
        for _ in 0..<8 {
            playground.session.send("Read the tokenizer and its tests")
            await playground.session.waitUntilIdle()
            percents.append(playground.session.contextUsage?.percent ?? -1)
        }

        XCTAssertEqual(percents.first, 0)
        XCTAssertGreaterThan(percents[2], percents[1])
        XCTAssertTrue(zip(percents, percents.dropFirst()).contains { $0 > $1 }, "never compacted: \(percents)")
        XCTAssertEqual(playground.session.status, .idle)
    }

    func testDebuggingShowsBothToolRoundsAsOneActivity() async {
        let playground = ChatPlayground(latency: .zero)
        playground.session.send("Why is a tokenizer test failing?")
        await playground.session.waitUntilIdle()

        let tools = playground.session.timeline.compactMap { item -> [ChatToolStep]? in
            if case .tools(let steps) = item.content { return steps }
            return nil
        }
        XCTAssertEqual(tools.count, 1)
        XCTAssertEqual(tools.first?.map(\.name), ["shell__test", "files__read"])
        XCTAssertEqual(tools.first?.map(\.state), [.succeeded, .succeeded])
        XCTAssertEqual(playground.store.exchanges.count, 3)
    }
}
