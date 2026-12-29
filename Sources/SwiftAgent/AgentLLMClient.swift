//
//  AgentLLMClient.swift
//  SwiftAgent
//
//  Protocol and error types for LLM chat completion clients used by agents.
//

import Foundation

public enum LLMError: Error, Sendable, CustomStringConvertible {
    case notConfigured
    case badURL
    case api(Int, String)
    case badResponse(String)

    public var description: String {
        switch self {
        case .notConfigured: return "LLM endpoint or API key not set — open Settings (⌘,)."
        case .badURL: return "Invalid LLM base URL — check Settings."
        case .api(let code, let message): return "LLM error \(code): \(message)"
        case .badResponse(let detail):
            return detail.isEmpty
                ? "Malformed response from the LLM endpoint."
                : "Malformed response from the LLM endpoint: \(detail)"
        }
    }
}

public protocol AgentLLMClient: Sendable {
    func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse
}

public extension AgentLLMClient {
    /// Repeats only this request on transient errors, preserving its connection and metadata.
    /// After the last attempt the original client error reaches the caller.
    func complete(
        _ request: ChatCompletionRequest,
        connection: LLMSnapshot,
        retryPolicy: LLMRetryPolicy
    ) async throws -> ChatCompletionResponse {
        guard retryPolicy.maxRetries > 0 else {
            return try await complete(request, connection: connection)
        }
        var remaining = retryPolicy.maxRetries
        var delay = retryPolicy.initialDelay
        while true {
            try Task.checkCancellation()
            do {
                return try await complete(request, connection: connection)
            } catch {
                try Task.checkCancellation()
                guard remaining > 0, retryPolicy.isTransient(error) else { throw error }
                remaining -= 1
                try await Task.sleep(for: delay)
                delay = min(delay * 2, LLMRetryPolicy.maximumDelay)
            }
        }
    }
}
