import SwiftAgent
@testable import SwiftAgentUI
import SwiftUI
import XCTest

final class ModelTests: XCTestCase {
    func testContextUsageReadsAsAPercentageOfTheWayToCompaction() {
        let started = ContextUsage(used: 300, limit: 250_000, unit: .tokens)
        XCTAssertEqual(started.percentText, "<1%")
        XCTAssertEqual(ContextUsage(used: 0, limit: 250_000, unit: .tokens).percentText, "0%")

        let filling = ContextUsage(used: 201_000, limit: 250_000, unit: .tokens)
        XCTAssertEqual(filling.percentText, "80%")
        XCTAssertEqual(filling.amount, "201k of 250k tokens")
        XCTAssertEqual(filling.level, .filling)
        XCTAssertEqual(ContextUsage(used: 13, limit: 31, unit: .toolRounds).amount, "13 of 31 tool rounds")
        XCTAssertEqual(ContextUsage(used: 9, limit: 10, unit: .toolRounds).level, .nearlyFull)
    }

    func testTurnsGroupEntriesByTurnInOrder() {
        let entries = [
            ContextEntry(id: "a", message: ChatMessage(role: "user", content: "old")),
            ContextEntry(id: "b", message: ChatMessage(role: "assistant", content: "old")),
            ContextEntry(id: "c", message: ChatMessage(role: "user", content: "q"), turnID: "t1", round: 1),
            ContextEntry(id: "d", message: ChatMessage(role: "assistant", content: "a"), turnID: "t1", round: 2),
            ContextEntry(id: "e", message: ChatMessage(role: "user", content: "q"), turnID: "t2", round: 1)
        ]

        let turns = ConversationTurn.turns(in: entries)

        XCTAssertEqual(turns.map { $0.entries.map(\.id) }, [["a", "b"], ["c", "d"], ["e"]])
        XCTAssertEqual(turns.map(\.number), [1, 2, 3])
        XCTAssertEqual(turns.map(\.rounds), [0, 2, 1])
        XCTAssertEqual(Set(turns.map(\.id)).count, 3)
    }

    func testCacheOrderFindsVolatileSectionsBeforeSteadierOnes() {
        let sections = [
            ContextSection(id: "role", kind: .instructions, stability: .fixed, text: "r"),
            ContextSection(id: "now", kind: .state, stability: .turn, text: "n"),
            ContextSection(id: "undeclared", kind: .state, text: "u"),
            ContextSection(id: "empty", kind: .memory, stability: .fixed, text: ""),
            ContextSection(id: "mem", kind: .memory, stability: .session, text: "m")
        ]

        let issues = CacheOrderIssue.issues(in: sections)

        XCTAssertEqual(issues.map(\.volatile.id), ["now"])
        XCTAssertEqual(issues.map(\.steadier.id), ["mem"])
    }

    func testHighlightRangesFollowUTF8OffsetsAndRejectSplitCharacters() {
        let text = "é{x}"
        let ok = TextHighlight(start: 2, length: 3, color: .red, label: "x")
        let split = TextHighlight(start: 1, length: 2, color: .red, label: "bad")
        let outside = TextHighlight(start: 4, length: 9, color: .red, label: "bad")

        XCTAssertEqual(TextHighlight.range(of: ok, in: text).map { String(text[$0]) }, "{x}")
        XCTAssertNil(TextHighlight.range(of: split, in: text))
        XCTAssertNil(TextHighlight.range(of: outside, in: text))
    }

    @MainActor
    func testRecordingClientRecordsOutcomesAndPassesRequestsThrough() async throws {
        let store = AgentInspectorStore(capacity: 2)
        let agent = AgentIdentity(id: "a1", name: "Helper")
        let conversation = AgentContext(id: "c", history: [ChatMessage(role: "user", content: "hi")])
        let client = store.recording(StubClient())
        let request = ChatCompletionRequest(
            model: "m",
            messages: [ChatMessage(role: "user", content: "hi")],
            metadata: AgentRequestMetadata(agent: agent, conversation: conversation)
        )

        let response = try await client.complete(request, connection: LLMSnapshot(baseURL: "", apiKey: ""))
        XCTAssertEqual(response.choices.first?.message.content, "echo: hi")
        do {
            _ = try await client.complete(ChatCompletionRequest(model: "fail", messages: []),
                                          connection: LLMSnapshot(baseURL: "", apiKey: ""))
            XCTFail("expected the stub to throw")
        } catch {}

        XCTAssertEqual(store.exchanges.count, 2)
        XCTAssertEqual(store.exchanges[0].response?.choices.first?.message.content, "echo: hi")
        XCTAssertNotNil(store.exchanges[0].duration)
        XCTAssertEqual(store.exchanges[1].failure, LLMError.badURL.description)
        XCTAssertEqual(store.agents.map(\.id), ["a1"])
        XCTAssertEqual(store.latestContext(forAgent: "a1")?.id, "c")
        XCTAssertEqual(store.exchanges(forAgent: "a1").count, 1)

        store.begin(ChatCompletionRequest(model: "m", messages: []))
        XCTAssertEqual(store.exchanges.count, 2, "capacity drops the oldest")
        XCTAssertTrue(store.exchanges[1].isPending)
    }
}

private struct StubClient: AgentLLMClient {
    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        guard request.model != "fail" else { throw LLMError.badURL }
        let text = "echo: " + (request.messages.last?.content ?? "")
        return ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: text))])
    }
}
