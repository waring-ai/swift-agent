import SwiftAgent
import SwiftAgentUI
import XCTest
@testable import SwiftAgentGallery

/// Runs every scenario through the real loop, so a change to the loop that breaks a script shows up here rather
/// than as a gallery page that quietly shows something else.
@MainActor
final class GalleryScenarioTests: XCTestCase {
    func testEveryScriptMatchesTheRoundsTheLoopAsksFor() async {
        for scenario in GalleryCatalogue.scenarios {
            let store = AgentInspectorStore(capacity: 1_000)
            let run = await ScenarioRunner.run(scenario, into: store)

            XCTAssertTrue(run.isFinished, scenario.id)
            XCTAssertEqual(run.conversations.count, scenario.agents.count, scenario.id)
            let exhausted = store.exchanges.filter {
                $0.response?.choices.first?.message.content == ScriptedLLMClient.exhaustedReply
            }
            XCTAssertTrue(exhausted.isEmpty, "\(scenario.id) ran out of scripted replies")
            if scenario.category != .failures {
                XCTAssertEqual(run.failures.map(\.message), [], scenario.id)
            }
        }
    }

    func testScenarioIDsAreUnique() {
        let ids = GalleryCatalogue.scenarios.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testEndpointFailuresFailTwoTurnsAndRecover() async throws {
        let store = AgentInspectorStore(capacity: 1_000)
        let run = await ScenarioRunner.run(.endpointFailures, into: store)

        XCTAssertEqual(run.failures.map(\.step), [0, 1])
        XCTAssertEqual(store.exchanges.filter { $0.failure != nil }.count, 2)
        let context = try XCTUnwrap(run.conversations.first?.context)
        XCTAssertEqual(context.entries.filter { $0.kind == .user }.count, 1, "failed turns leave no entries")
    }

    func testSummaryScenarioSendsCompactionRequestsAndFoldsEntries() async throws {
        let store = AgentInspectorStore(capacity: 1_000)
        let run = await ScenarioRunner.run(.llmSummary, into: store)

        let compactions = store.exchanges.filter { $0.metadata?.purpose == .compaction }
        XCTAssertFalse(compactions.isEmpty)
        XCTAssertEqual(compactions.first?.request.model, "summarizer-small")
        let context = try XCTUnwrap(run.conversations.first?.context)
        XCTAssertTrue(context.entries.contains { !$0.isActive })
        XCTAssertTrue(context.entries.contains { $0.kind == .summary })
    }

    func testMaskingScenarioRewritesOlderToolResults() async throws {
        let store = AgentInspectorStore(capacity: 1_000)
        await ScenarioRunner.run(.observationMasking, into: store)

        let last = try XCTUnwrap(store.exchanges.last?.metadata?.window)
        XCTAssertTrue(last.slots.contains { $0.isMasked || $0.projection != nil })
    }

    func testSelfManagedScenarioRecoversTheFile() async throws {
        let store = AgentInspectorStore(capacity: 1_000)
        let run = await ScenarioRunner.run(.selfManaged, into: store)

        let context = try XCTUnwrap(run.conversations.first?.context)
        let read = context.entries.last { $0.message.name == "read_context_history" }
        XCTAssertTrue(read?.message.content?.contains(GalleryFixtures.tokenizerSource) == true)
        XCTAssertTrue(store.exchanges.contains { $0.request.messages.contains(where: ArchiveCompactor.isPointer) })
    }

    func testSearchableHistoryScenarioReadsTheArchivedLog() async throws {
        let store = AgentInspectorStore(capacity: 1_000)
        let run = await ScenarioRunner.run(.searchableHistory, into: store)

        let context = try XCTUnwrap(run.conversations.first?.context)
        let results = context.entries.filter { $0.message.name == "read_context_history" }
        XCTAssertTrue(results.last?.message.content?.contains("9a8b7c6") == true, "\(results.map(\.message.content))")
        let lastTurn = try XCTUnwrap(store.exchanges.last)
        XCTAssertFalse(lastTurn.request.messages.contains { $0.content == GalleryFixtures.commitLog })
    }

    func testAgentsScenarioAttributesRequestsToEachAgent() async {
        let store = AgentInspectorStore(capacity: 1_000)
        await ScenarioRunner.run(.coordinatorAndHelpers, into: store)

        XCTAssertEqual(store.agents.map(\.id), ["coordinator", "helper.researcher", "helper.tester"])
        XCTAssertEqual(store.exchanges(forAgent: "helper.tester").first?.request.model, "fast-small")
    }

    func testDelegationScenarioKeepsEachHelpersOutcome() async throws {
        let store = AgentInspectorStore(capacity: 1_000)
        let run = await ScenarioRunner.run(.delegation, into: store)

        let context = try XCTUnwrap(run.conversations.first?.context)
        let helpers = ChatTimelineItem.items(in: context).flatMap { item -> [ChatHelper] in
            if case .tools(let steps) = item.content { return steps.flatMap(\.helpers) }
            return []
        }
        XCTAssertEqual(helpers.map(\.run.outcome), [.finished, .cutShort, .failed])
        XCTAssertEqual(helpers.map(\.toolCount), [1, 2, 0])
    }

    func testOpensExportedContextsAndPlainMessageArrays() throws {
        let context = AgentContext(history: [
            ChatMessage(role: "user", content: "Hello"),
            ChatMessage(role: "assistant", content: "Hi")
        ])
        XCTAssertEqual(try OpenedContext.decode(JSONEncoder().encode(context)), context)
        XCTAssertEqual(try OpenedContext.decode(JSONEncoder().encode(context.history)).history, context.history)
        XCTAssertThrowsError(try OpenedContext.decode(Data(#"{"nope":1}"#.utf8)))
    }
}
