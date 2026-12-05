import SwiftAgent
@testable import SwiftAgentUI
import SwiftUI
import XCTest

final class FloatingPanelLayoutTests: XCTestCase {
    private typealias Layout = FloatingPanelLayout<EmptyView, EmptyView, EmptyView, EmptyView>

    func testPanelsKeepTheirWidthsWhenThereIsRoom() {
        let widths = Layout.fittedWidths(leading: 300, trailing: 400, available: 1_200, showsTrailing: true)
        XCTAssertEqual(widths.leading, 300)
        XCTAssertEqual(widths.trailing, 400)
    }

    func testLeadingPanelNarrowsToLeaveTheCanvasRoom() {
        // 900 - 24 margins - 400 trailing - 12 gap - 160 canvas leaves 304; at 800 it leaves 204, under the minimum.
        XCTAssertEqual(Layout.fittedWidths(leading: 320, trailing: 400, available: 900, showsTrailing: true).leading, 304)
        XCTAssertEqual(Layout.fittedWidths(leading: 320, trailing: 400, available: 800, showsTrailing: true).leading, 320)
        XCTAssertEqual(Layout.fittedWidths(leading: 320, trailing: 400, available: 800, showsTrailing: false).leading, 320)
    }

    func testBarSpansTheWidthWhenCrampedBetweenPanels() {
        let insets = EdgeInsets(top: 0, leading: 312, bottom: 80, trailing: 412)
        XCTAssertFalse(Layout.barSpansWidth(available: 1_200, insets: insets, minimum: 440))
        XCTAssertTrue(Layout.barSpansWidth(available: 1_000, insets: insets, minimum: 440))
    }

    func testPanelsNeverOutgrowTheWindow() {
        let widths = Layout.fittedWidths(leading: 300, trailing: 400, available: 360, showsTrailing: true)
        XCTAssertEqual(widths.trailing, 336)
        XCTAssertEqual(widths.leading, 300)
    }
}

final class FloatingModalTests: XCTestCase {
    private typealias Modal = FloatingModal<EmptyView>

    func testModalKeepsItsSizeWhenThereIsRoom() {
        let size = Modal.fittedSize(CGSize(width: 640, height: 560), in: CGSize(width: 1_200, height: 800))
        XCTAssertEqual(size, CGSize(width: 640, height: 560))
    }

    func testModalShrinksToFitInsideTheMargins() {
        let size = Modal.fittedSize(CGSize(width: 640, height: 560), in: CGSize(width: 500, height: 400))
        XCTAssertEqual(size, CGSize(width: 476, height: 376))
    }

    func testModalNeverHasANegativeSize() {
        let size = Modal.fittedSize(CGSize(width: 640, height: 560), in: CGSize(width: 10, height: 0))
        XCTAssertEqual(size, .zero)
    }
}

final class ChatScrollFollowerTests: XCTestCase {
    func testScrollingUpStopsFollowingAndGrowthDoesNot() {
        var follower = ChatScrollFollower()
        follower.update(ChatScrollMetrics(offset: -600, height: 1_000), viewport: 400)

        follower.update(ChatScrollMetrics(offset: -600, height: 1_400), viewport: 400)
        XCTAssertTrue(follower.isFollowing, "a reply arriving is not the person scrolling")

        follower.update(ChatScrollMetrics(offset: -300, height: 1_400), viewport: 400)
        XCTAssertFalse(follower.isFollowing)

        follower.update(ChatScrollMetrics(offset: -980, height: 1_400), viewport: 400)
        XCTAssertTrue(follower.isFollowing, "back at the end follows again")
    }

    func testMovingDownTowardsTheEndNeverStopsFollowing() {
        var follower = ChatScrollFollower()
        follower.update(ChatScrollMetrics(offset: -600, height: 1_400), viewport: 400)
        follower.update(ChatScrollMetrics(offset: -800, height: 1_400), viewport: 400)
        XCTAssertTrue(follower.isFollowing)
    }

    func testResumeClearsUnseen() {
        var follower = ChatScrollFollower()
        follower.update(ChatScrollMetrics(offset: -600, height: 1_000), viewport: 400)
        follower.update(ChatScrollMetrics(offset: -100, height: 1_000), viewport: 400)
        follower.hasUnseen = true

        follower.resume()

        XCTAssertTrue(follower.isFollowing)
        XCTAssertFalse(follower.hasUnseen)
    }
}

final class AgentPresenceTests: XCTestCase {
    func testTreeOrdersChildrenUnderParentsAndKeepsOrphans() {
        let agents = [
            presence("b", parent: "a"),
            presence("a"),
            presence("c", parent: "a"),
            presence("d", parent: "missing"),
            presence("e", parent: "b")
        ]

        let tree = AgentPresence.tree(agents)

        XCTAssertEqual(tree.map(\.agent.id), ["a", "b", "e", "c", "d"])
        XCTAssertEqual(tree.map(\.depth), [0, 1, 2, 1, 0])
    }

    func testTreeKeepsAgentsInAParentCycle() {
        let tree = AgentPresence.tree([presence("a", parent: "b"), presence("b", parent: "a")])
        XCTAssertEqual(Set(tree.map(\.agent.id)), ["a", "b"])
    }

    func testMapCentresParentsOverTheirChildren() {
        let layout = AgentTeamMap.layout([presence("lead"), presence("x", parent: "lead"), presence("y", parent: "lead")])

        XCTAssertEqual(layout["lead"], CGPoint(x: 0.5, y: 0))
        XCTAssertEqual(layout["x"], CGPoint(x: 0, y: 1))
        XCTAssertEqual(layout["y"], CGPoint(x: 1, y: 1))
    }

    func testMapKeepsAgentsInsideTheUncoveredArea() {
        let area = AgentTeamMap.area(
            in: CGSize(width: 1_000, height: 600),
            insets: EdgeInsets(top: 0, leading: 312, bottom: 100, trailing: 412)
        )
        XCTAssertEqual(area.minX, 392)
        XCTAssertEqual(area.maxX, 508)
        XCTAssertEqual(area.minY, 96)
        XCTAssertEqual(area.maxY, 436)
    }

    func testCrampedMapWidensRatherThanOverlapping() {
        let area = AgentTeamMap.area(
            in: CGSize(width: 820, height: 600),
            insets: EdgeInsets(top: 0, leading: 236, bottom: 0, trailing: 412),
            columns: 2
        )
        XCTAssertEqual(area.width, 150)
        XCTAssertEqual(area.midX, 236 + (820 - 236 - 412) / 2)
    }

    func testActivityFollowsTheChatStatus() {
        XCTAssertEqual(AgentActivity(.working), .working(nil))
        XCTAssertEqual(AgentActivity(.failed("503")), .failed("503"))
        XCTAssertEqual(AgentActivity.working("Running tests").title, "Running tests")
        XCTAssertEqual(AgentActivity.idle.title, "Ready")
    }

    private func presence(_ id: String, parent: String? = nil) -> AgentPresence {
        AgentPresence(AgentIdentity(id: id, name: id.uppercased(), parentID: parent))
    }
}

@MainActor
final class ConversationReplayTests: XCTestCase {
    private let lead = AgentIdentity(id: "lead", name: "Lead")
    private let helper = AgentIdentity(id: "helper", name: "Helper", parentID: "lead")

    func testRecordingAddsOnlyNewEntriesAndFollowsWhileLive() {
        let replay = ConversationReplay()
        var context = AgentContext()
        context.append(ChatMessage(role: "user", content: "Hi"), turnID: "t1", round: 1)
        replay.record(context, for: lead)
        replay.record(context, for: lead)
        XCTAssertEqual(replay.steps.count, 1)
        XCTAssertEqual(replay.position, 1)

        context.append(ChatMessage(role: "assistant", content: "Hello"), turnID: "t1", round: 1)
        replay.record(context, for: lead)
        XCTAssertEqual(replay.position, 2)
        XCTAssertEqual(replay.current?.summary, "Lead: “Hello”")
    }

    func testPausedReplayStaysWhileStepsArriveAndShowsEntriesAsTheyStood() {
        let replay = ConversationReplay()
        replay.append(entry("u1", .user, "Find the bug"), for: lead)
        replay.append(entry("h1", .user, "Run the tests"), for: helper)
        replay.pause()

        replay.append(entry("a1", .assistant, "Found it"), for: lead)

        XCTAssertEqual(replay.position, 2)
        XCTAssertEqual(replay.entries(for: "lead").map(\.id), ["u1"])
        XCTAssertTrue(replay.hasStarted("helper"))
        XCTAssertEqual(replay.agents.map(\.id), ["lead", "helper"])

        replay.step()
        XCTAssertTrue(replay.isLive, "stepping onto the latest follows again")
        XCTAssertEqual(replay.entries(for: "lead").map(\.id), ["u1", "a1"])
    }

    func testEntriesFoldedByALaterSummaryShowActiveBeforeIt() {
        var folded = entry("u1", .user, "Old question")
        folded.state = .summarized(by: "s1")
        let replay = ConversationReplay(steps: [
            .init(agent: lead, entry: folded),
            .init(agent: lead, entry: entry("s1", .user, "\(LLMSummaryCompactor.checkpointHeader)\nSummary"))
        ], isLive: false)

        replay.seek(to: 1)
        XCTAssertEqual(replay.entries(for: "lead").first?.state, .active)

        replay.seek(to: 2)
        XCTAssertEqual(replay.entries(for: "lead").first?.state, .summarized(by: "s1"))
    }

    func testSeekClampsAndStepBackPauses() {
        let replay = ConversationReplay(context: InspectorSamples.context, agent: lead)
        XCTAssertEqual(replay.position, 0)

        replay.seek(to: 1_000)
        XCTAssertEqual(replay.position, replay.steps.count)
        XCTAssertEqual(replay.mode, .paused)

        replay.stepBack()
        XCTAssertEqual(replay.position, replay.steps.count - 1)
        replay.seek(to: -4)
        XCTAssertEqual(replay.position, 0)
        XCTAssertEqual(replay.current, nil)
    }

    func testPlayingReachesTheLatestAndGoesLive() async throws {
        let replay = ConversationReplay(context: InspectorSamples.context, agent: lead)
        replay.stepInterval = .milliseconds(1)
        replay.speed = 8

        replay.play()
        XCTAssertTrue(replay.isPlaying)
        for _ in 0..<200 where !replay.isLive {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertTrue(replay.isLive)
        XCTAssertEqual(replay.position, replay.steps.count)
    }

    func testSummariesNameToolsAndFailures() {
        let call = ToolCall(id: "c1", function: FunctionCall(name: "files__read", arguments: #"{"path":"A.swift"}"#))
        let asked = ContextEntry(id: "a", message: ChatMessage(role: "assistant", tool_calls: [call]))
        let failed = ContextEntry(
            id: "r",
            message: ChatMessage(role: "tool", content: "ERROR: missing", tool_call_id: "c1", name: "files__read")
        )

        XCTAssertEqual(ConversationReplay.Step(agent: helper, entry: asked).summary, "Helper: Read A.swift")
        XCTAssertEqual(ConversationReplay.Step(agent: helper, entry: failed).summary, "Read failed for Helper")
    }

    private func entry(_ id: String, _ kind: ContextEntry.Kind, _ text: String) -> ContextEntry {
        ContextEntry(id: id, message: ChatMessage(role: kind == .assistant ? "assistant" : "user", content: text))
    }
}
