//
//  RecordingLLMClient.swift
//  SwiftAgentUI
//
//  An `AgentLLMClient` that passes every request through to another and
//  records it, with its response or failure, in an `AgentInspectorStore`.
//  The request goes through unchanged, so recording never alters what the
//  agent does.
//

import SwiftAgent

/// Sends requests through `base` and records each in `store`.
public struct RecordingLLMClient: AgentLLMClient {
    public let base: any AgentLLMClient
    public let store: AgentInspectorStore

    public init(base: any AgentLLMClient, store: AgentInspectorStore) {
        self.base = base
        self.store = store
    }

    public func complete(_ request: ChatCompletionRequest, connection: LLMSnapshot) async throws -> ChatCompletionResponse {
        let id = await store.begin(request)
        do {
            let response = try await base.complete(request, connection: connection)
            await store.complete(id, with: response)
            return response
        } catch {
            await store.fail(id, with: error)
            throw error
        }
    }
}
