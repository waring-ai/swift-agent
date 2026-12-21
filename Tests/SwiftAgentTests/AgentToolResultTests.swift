import XCTest
@testable import SwiftAgent

/// Answers the first round with a call to `snapshot`, then replies.
private actor SnapshotLLMClient: AgentLLMClient {
    private(set) var requests: [ChatCompletionRequest] = []

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        requests.append(request)
        guard requests.count == 1 else {
            return ChatCompletionResponse(choices: [Choice(message: ChatMessage(role: "assistant", content: "Seen."))])
        }
        return ChatCompletionResponse(choices: [Choice(message: ChatMessage(
            role: "assistant",
            tool_calls: [ToolCall(id: "call-1", function: FunctionCall(name: "snapshot", arguments: "{}"))]
        ))])
    }
}

private struct SnapshotTool: AgentTool {
    static let png = Data([0x89, 0x50, 0x4E, 0x47])

    let id = "snapshot"
    var definitions: [AgentToolDefinition] {
        [AgentToolDefinition(name: "snapshot", description: "Shows the screen.", parameters: .object([:]))]
    }

    func callResult(name: String, arguments: JSONValue) async throws -> AgentToolResult {
        .image(.data(Self.png, mimeType: "image/png", name: "screen.png"), caption: "The screen.")
    }

    func call(name: String, arguments: JSONValue) async throws -> String {
        try await callResult(name: name, arguments: arguments).text
    }
}

private struct TextTool: AgentTool {
    let id = "text"
    var definitions: [AgentToolDefinition] { [] }
    func call(name: String, arguments: JSONValue) async throws -> String { "plain" }
}

private struct TextProvider: AgentToolProvider {
    func systemPrompt() async -> String { "" }
    func availableTools() async -> [AgentToolDefinition] { [] }
    func execute(name: String, arguments: JSONValue) async throws -> String { "executed \(name)" }
}

final class AgentToolResultTests: XCTestCase {
    // MARK: - Through the loop

    func testAnImageResultReachesTheNextRequestAsContentParts() async throws {
        let llm = SnapshotLLMClient()
        let result = try await AgentLoop.runConversationalTurn(
            context: AgentContext(),
            userPrompt: "What is on screen?",
            model: "test-model",
            connection: LLMSnapshot(baseURL: "https://example.com", apiKey: "test"),
            llm: llm,
            provider: StaticAgentToolProvider(systemPrompt: "System.", tools: [SnapshotTool()])
        )
        let traces = result.toolCalls

        let requests = await llm.requests
        XCTAssertEqual(requests.count, 2)
        let toolMessage = try XCTUnwrap(requests[1].messages.first { $0.role == "tool" })
        XCTAssertEqual(toolMessage.parts, [
            .text("The screen."),
            .image(.data(SnapshotTool.png, mimeType: "image/png", name: "screen.png"))
        ])
        XCTAssertEqual(toolMessage.tool_call_id, "call-1")
        XCTAssertEqual(traces.first?.resultSummary, "The screen. [image: screen.png]")
    }

    // MARK: - Defaults

    func testTextToolsAndProvidersAnswerResultsWithTheirText() async throws {
        let toolResult = try await TextTool().callResult(name: "text", arguments: .object([:]))
        XCTAssertEqual(toolResult, "plain")

        let providerResult = try await TextProvider().executeResult(name: "x", arguments: .object([:]))
        XCTAssertEqual(providerResult.text, "executed x")
        XCTAssertEqual(providerResult.attachments, [])
    }

    func testStaticProviderPassesAttachmentsAndAnswersExecuteWithText() async throws {
        let provider = StaticAgentToolProvider(systemPrompt: "", tools: [SnapshotTool()])
        let result = try await provider.executeResult(name: "snapshot", arguments: .object([:]))
        XCTAssertEqual(result.attachments.map(\.name), ["screen.png"])
        let text = try await provider.execute(name: "snapshot", arguments: .object([:]))
        XCTAssertEqual(text, "The screen.")
    }

    func testAttachmentsAreSentAsImagesOrFilesByMediaType() {
        let result = AgentToolResult(text: "Two", attachments: [
            .data(Data([1]), mimeType: "image/jpeg"),
            .data(Data([2]), mimeType: "application/pdf", name: "report.pdf")
        ])
        XCTAssertEqual(result.parts, [
            .text("Two"),
            .image(.data(Data([1]), mimeType: "image/jpeg")),
            .file(.data(Data([2]), mimeType: "application/pdf", name: "report.pdf"))
        ])
        XCTAssertEqual(result.summary, "Two [image: image/jpeg] [file: report.pdf]")
    }

    // MARK: - Masking

    func testMaskingReplacesAnImageEvenWithLittleText() {
        let messages = [
            ChatMessage(role: "assistant", tool_calls: [ToolCall(id: "c0", function: FunctionCall(name: "snapshot", arguments: "{}"))]),
            ChatMessage(role: "tool", parts: [.image(.data(Data([1]), mimeType: "image/png"))],
                        tool_call_id: "c0", name: "snapshot"),
            ChatMessage(role: "assistant", tool_calls: [ToolCall(id: "c1", function: FunctionCall(name: "snapshot", arguments: "{}"))]),
            ChatMessage(role: "tool", content: "ok", tool_call_id: "c1", name: "snapshot")
        ]
        let masked = ObservationMaskingCompactor(window: 1, minCharactersToMask: 50).compact(messages)
        XCTAssertEqual(masked[1].parts, [.text("Previous 1 image omitted for brevity.")])
        XCTAssertEqual(masked[3], messages[3])
        XCTAssertEqual(
            ObservationMaskingCompactor.placeholder(for: "a\nb", images: 2, files: 1),
            "Previous 2 lines, 2 images and 1 file omitted for brevity."
        )
    }

    // MARK: - Text-only endpoints

    func testAttachmentsMoveToAUserMessageAfterTheRoundsResults() {
        let image = ChatAttachment.data(Data([1]), mimeType: "image/png")
        let messages = [
            ChatMessage(role: "user", content: "Look"),
            ChatMessage(role: "assistant", tool_calls: [
                ToolCall(id: "c1", function: FunctionCall(name: "snapshot", arguments: "{}")),
                ToolCall(id: "c2", function: FunctionCall(name: "echo", arguments: "{}"))
            ]),
            ChatMessage(role: "tool", parts: [.text("The screen."), .image(image)], tool_call_id: "c1", name: "snapshot"),
            ChatMessage(role: "tool", content: "echoed", tool_call_id: "c2", name: "echo"),
            ChatMessage(role: "assistant", content: "Seen.")
        ]

        let moved = messages.movingToolAttachmentsToUserMessages()

        XCTAssertEqual(moved.map(\.role), ["user", "assistant", "tool", "tool", "user", "assistant"])
        guard moved.count == 6 else { return XCTFail("Expected six messages, got \(moved.count)") }
        XCTAssertEqual(moved[2].parts, [.text("The screen.\n[1 attachment sent in the next user message]")])
        XCTAssertEqual(moved[3], messages[3])
        XCTAssertEqual(moved[4].parts, [.text("Returned by the snapshot tool (call c1):"), .image(image)])
        XCTAssertEqual(moved[5], messages[4])
        XCTAssertEqual(messages.dropLast().map { $0 }.movingToolAttachmentsToUserMessages().last?.role, "user")

        let textOnly = Array(messages[0...1]) + [messages[3]]
        XCTAssertEqual(textOnly.movingToolAttachmentsToUserMessages(), textOnly)
    }
}
