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
