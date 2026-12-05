import SwiftAgent
@testable import SwiftAgentGallery
import SwiftAgentUI
import XCTest

@MainActor
final class TeamWorkspaceTests: XCTestCase {
    func testRunRecordsEveryAgentIntoTheReplayAndFinishes() async throws {
        let workspace = TeamWorkspace(latency: .zero)
        workspace.run()
        XCTAssertTrue(workspace.isRunning)
        XCTAssertEqual(workspace.agents.first?.activity, .working(nil))

        for _ in 0..<400 where workspace.isRunning {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertFalse(workspace.isRunning)
        XCTAssertTrue(workspace.failures.isEmpty)
        XCTAssertEqual(Set(workspace.replay.agents.map(\.id)), ["coordinator", "helper.researcher", "helper.tester"])
        XCTAssertTrue(workspace.replay.isLive)
        XCTAssertFalse(workspace.replay.isReceiving)
        XCTAssertEqual(workspace.agents.map(\.activity), [.idle, .idle, .idle])
        XCTAssertEqual(workspace.status, "Finished")
    }

    func testLookingBackShowsTheAgentOfTheShownStepAtWork() async throws {
        let workspace = TeamWorkspace(latency: .zero)
        workspace.run()
        for _ in 0..<400 where workspace.isRunning {
            try await Task.sleep(for: .milliseconds(5))
        }

        workspace.replay.seek(to: 1)

        XCTAssertEqual(workspace.agents.map(\.activity), [.working(nil), .notStarted, .notStarted])
        XCTAssertTrue(workspace.status.hasPrefix("Looking back"))
    }
}
