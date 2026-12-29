import XCTest
@testable import SwiftAgent

private actor ScriptedClient: AgentLLMClient {
    enum Reply {
        case failure(any Error)
        case tool
        case text
    }

    private let replies: [Reply]
    private(set) var requests: [ChatCompletionRequest] = []
    private(set) var connections: [LLMSnapshot] = []

    init(_ replies: [Reply]) {
        self.replies = replies
    }

    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        let index = requests.count
        requests.append(request)
        connections.append(connection)
        guard replies.indices.contains(index) else { throw LLMError.badResponse("Unexpected request") }

        switch replies[index] {
        case .failure(let error):
            throw error
        case .tool:
            let call = ToolCall(id: "c1", function: FunctionCall(name: "save", arguments: "{}"))
            let message = ChatMessage(role: "assistant", tool_calls: [call])
            return ChatCompletionResponse(choices: [Choice(message: message)])
        case .text:
            let message = ChatMessage(role: "assistant", content: "Done.")
            return ChatCompletionResponse(choices: [Choice(message: message)])
        }
    }
}

private actor SaveProvider: AgentToolProvider {
    private(set) var saves = 0

    func systemPrompt() async -> String { "" }

    func availableTools() async -> [AgentToolDefinition] {
        [AgentToolDefinition(name: "save", description: "", parameters: .object([:]))]
    }

    func execute(name: String, arguments: JSONValue) async throws -> String {
        saves += 1
        return "Saved"
    }
}

final class LLMRetryPolicyTests: XCTestCase {
    private enum ProviderError: Error { case disconnected }

    private let connection = LLMSnapshot(baseURL: "https://example.com", apiKey: "test")
    private let request = ChatCompletionRequest(model: "test", messages: [])
    private let immediate = LLMRetryPolicy(initialDelay: .zero)

    func testTransientFailuresKeepRequestAndConnection() async throws {
        let client = ScriptedClient([.failure(URLError(.timedOut)), .failure(LLMError.api(429, "busy")), .text])
        let response = try await client.complete(request, connection: connection, retryPolicy: immediate)
        let connections = await client.connections
        let requests = await client.requests
        XCTAssertEqual(connections, Array(repeating: connection, count: 3))
        XCTAssertEqual(requests.map(\.model), Array(repeating: request.model, count: 3))
        XCTAssertEqual(response.choices.first?.message.content, "Done.")
    }

    func testProviderClassificationExtendsTransientErrorsAndExcludesCancellation() async throws {
        let policy = LLMRetryPolicy(initialDelay: .zero) { $0 is ProviderError }
        let client = ScriptedClient([.failure(ProviderError.disconnected), .failure(LLMError.api(502, "")), .text])
        _ = try await client.complete(request, connection: connection, retryPolicy: policy)

        let permissive = LLMRetryPolicy { _ in true }
        XCTAssertFalse(permissive.isTransient(CancellationError()))
        XCTAssertFalse(permissive.isTransient(URLError(.cancelled)))
        XCTAssertFalse(permissive.isTransient(AgentLoopError.cancelled))
        XCTAssertFalse(permissive.isTransient(AgentLoopError.budgetExceeded("stop")))
    }

    func testPermanentFailuresAndExhaustionReturnTheLastError() async throws {
        for status in [401, 503] {
            let client = ScriptedClient([
                .failure(LLMError.api(status, "first")),
                .failure(LLMError.api(status, "last")),
                .text
            ])
            let policy = LLMRetryPolicy(maxRetries: 1, initialDelay: .zero)
            do {
                _ = try await client.complete(request, connection: connection, retryPolicy: policy)
                XCTFail("Expected failure")
            } catch LLMError.api(let code, let message) {
                XCTAssertEqual(code, status)
                XCTAssertEqual(message, status == 401 ? "first" : "last")
            }
            let count = await client.requests.count
            XCTAssertEqual(count, status == 401 ? 1 : 2)
        }
    }

    func testCancellationInterruptsBackoff() async throws {
        let client = ScriptedClient([.failure(ProviderError.disconnected), .text])
        let retrying = expectation(description: "Transient failure")
        let policy = LLMRetryPolicy(initialDelay: .seconds(10)) { _ in
            retrying.fulfill()
            return true
        }
        let task = Task { [request, connection] in
            try await client.complete(request, connection: connection, retryPolicy: policy)
        }
        await fulfillment(of: [retrying], timeout: 2)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        let count = await client.requests.count
        XCTAssertEqual(count, 1)
    }

    func testTurnDoesNotRetryByDefault() async throws {
        let client = ScriptedClient([.failure(LLMError.api(503, "busy")), .text])
        do {
            _ = try await AgentLoop.runConversationalTurn(
                history: [],
                userPrompt: "Save",
                model: "test",
                connection: connection,
                llm: client,
                provider: SaveProvider()
            )
            XCTFail("Expected failure")
        } catch LLMError.api(503, _) {}
        let count = await client.requests.count
        XCTAssertEqual(count, 1)
    }

    func testRetryAfterToolDoesNotRepeatItsWorkOrSpendARound() async throws {
        let client = ScriptedClient([.tool, .failure(LLMError.api(503, "busy")), .text])
        let provider = SaveProvider()
        let result = try await AgentLoop.runConversationalTurn(
            history: [],
            userPrompt: "Save",
            model: "test",
            maxIterations: 2,
            connection: connection,
            llm: client,
            retryPolicy: immediate,
            provider: provider
        )

        let requests = await client.requests
        let saves = await provider.saves
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(result.toolCalls.map(\.result), ["Saved"])
        XCTAssertEqual(result.spend.calls, 2)
        XCTAssertEqual(requests.map { $0.metadata?.round }, [1, 2, 2])
        XCTAssertEqual(Set(requests.compactMap { $0.metadata?.turnID }).count, 1)
        XCTAssertEqual(requests.last?.messages, requests.dropLast().last?.messages)
    }

    func testAutomaticSummaryAndNextRoundHaveIndependentRetryLimits() async throws {
        let busy = LLMError.api(503, "busy")
        let client = ScriptedClient([.tool, .failure(busy), .text, .failure(busy), .text])
        let result = try await AgentLoop.runConversationalTurn(
            context: AgentContext(),
            userPrompt: "Save",
            model: "test",
            compaction: LLMSummaryCompactor(accumulateTurns: 1, tailTurns: 0),
            connection: connection,
            llm: client,
            retryPolicy: LLMRetryPolicy(maxRetries: 1, initialDelay: .zero),
            provider: SaveProvider()
        )

        let requests = await client.requests
        XCTAssertEqual(requests.map { $0.metadata?.purpose }, [.turn, .compaction, .compaction, .turn, .turn])
        XCTAssertEqual(requests.map { $0.metadata?.round }, [1, 2, 2, 2, 2])
        XCTAssertEqual(result.toolCalls.count, 1)
    }

    func testManualCompactionRetriesWithTheSameAttribution() async throws {
        let client = ScriptedClient([.failure(URLError(.networkConnectionLost)), .text])
        let history = [ChatMessage(role: "user", content: "Hi"), ChatMessage(role: "assistant", content: "Hello")]
        let result = try await AgentLoop.compact(
            context: AgentContext(history: history),
            model: "test",
            compaction: LLMSummaryCompactor(),
            connection: connection,
            llm: client,
            retryPolicy: immediate
        )

        let requests = await client.requests
        XCTAssertTrue(result.didCompact)
        XCTAssertEqual(requests.map { $0.metadata?.purpose }, [.compaction, .compaction])
        XCTAssertEqual(Set(requests.compactMap { $0.metadata?.turnID }).count, 1)
    }
}
