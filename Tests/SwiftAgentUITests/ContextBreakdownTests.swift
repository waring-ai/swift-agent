import SwiftAgent
@testable import SwiftAgentUI
import XCTest

final class ContextBreakdownTests: XCTestCase {
    func testContextBreakdownSplitsPromptAndConversationAndCountsFoldedEntries() {
        var context = AgentContext([
            ContextSection(id: "role", kind: .instructions, text: String(repeating: "a", count: 40)),
            ContextSection(id: "empty", kind: .memory, text: ""),
            ContextSection(id: "state", kind: .state, text: String(repeating: "b", count: 8))
        ])
        context.append(ChatMessage(role: "user", content: "1234"))
        context.append(ChatMessage(role: "assistant", content: "12345678"))
        context.applyCompaction([ChatMessage(role: "user", content: "\(LLMSummaryCompactor.checkpointHeader) s")])

        let breakdown = ContextBreakdown(context: context, measure: .utf8Bytes)

        XCTAssertEqual(breakdown.sections.map(\.id), ["role", "state"])
        XCTAssertEqual(breakdown.size(of: .prompt(.instructions)), 40)
        XCTAssertEqual(breakdown.size(of: .prompt(.state)), 8)
        XCTAssertEqual(breakdown.promptSize, 48)
        XCTAssertEqual(breakdown.size(of: .conversation(.summary)), LLMSummaryCompactor.checkpointHeader.utf8.count + 2)
        XCTAssertEqual(breakdown.size(of: .conversation(.user)), 0)
        XCTAssertEqual(breakdown.summarizedCount, 2)
        XCTAssertEqual(breakdown.summarizedSize, 12)
        XCTAssertEqual(breakdown.total, breakdown.promptSize + breakdown.conversationSize)
    }

    func testRequestBreakdownReadsManifestWindowAndTools() {
        var conversation = AgentContext([
            ContextSection(id: "role", kind: .instructions, text: "You help."),
            ContextSection(id: "mem", kind: .memory, text: "Likes tea.")
        ])
        let user = conversation.append(ChatMessage(role: "user", content: "hello"))
        let (system, segments) = conversation.rendered(message: 0)
        let tool = ChatTool(function: FunctionDef(name: "look", description: "Looks.", parameters: .object([:])))
        let request = ChatCompletionRequest(
            model: "m",
            messages: [ChatMessage(role: "system", content: system), user.message],
            tools: [tool],
            metadata: AgentRequestMetadata(
                context: ContextManifest(segments: segments),
                conversation: conversation,
                window: ContextWindow(slots: [.init(message: 1, entryID: user.id)])
            )
        )

        let breakdown = ContextBreakdown(request: request, measure: .utf8Bytes)

        XCTAssertEqual(breakdown.sections.map(\.id), ["role", "mem"])
        XCTAssertEqual(breakdown.size(of: .prompt(.instructions)), 9)
        XCTAssertEqual(breakdown.size(of: .prompt(.memory)), 10)
        XCTAssertEqual(breakdown.size(of: .undescribed), 0, "the separator alone is not undescribed text")
        XCTAssertNil(breakdown.slices.first { $0.category == .undescribed })
        XCTAssertEqual(breakdown.size(of: .conversation(.user)), 5)
        XCTAssertEqual(breakdown.size(of: .tools), ContextMeasure.utf8Bytes.size(of: tool))
    }

    func testRequestBreakdownWithoutMetadataCountsSystemAsUndescribed() {
        let request = ChatCompletionRequest(model: "m", messages: [
            ChatMessage(role: "system", content: "abc"),
            ChatMessage(role: "tool", content: "ok", tool_call_id: "1")
        ])

        let breakdown = ContextBreakdown(request: request, measure: .utf8Bytes)

        XCTAssertEqual(breakdown.size(of: .undescribed), 3)
        XCTAssertEqual(breakdown.size(of: .conversation(.toolResult)), 2)
    }

    func testMeasuresSizeAndFormat() {
        XCTAssertEqual(ContextMeasure.tokens.size(of: "12345"), 2)
        XCTAssertEqual(ContextMeasure.tokens.size(of: ""), 0)
        XCTAssertEqual(ContextMeasure.characters.size(of: "é👍"), 2)
        XCTAssertEqual(ContextMeasure.utf8Bytes.size(of: "é"), 2)
        let call = ChatMessage(role: "assistant", tool_calls: [ToolCall(id: "1", function: FunctionCall(name: "ab", arguments: "{}"))])
        XCTAssertEqual(ContextMeasure.utf8Bytes.size(of: call), 4)
        XCTAssertEqual(ContextMeasure.compact(950), "950")
        XCTAssertEqual(ContextMeasure.compact(12_400), "12.4k")
        XCTAssertEqual(ContextMeasure.compact(2_000), "2k")
        XCTAssertEqual(ContextMeasure.tokens.format(1_500), "~1.5k tokens")
    }
}
