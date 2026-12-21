//
//  MockTool.swift
//  SwiftAgentGallery
//
//  A tool with one function whose answers come from a closure, so a scenario
//  can return canned output, vary it by argument, return images, or throw.
//

import SwiftAgent

/// One function an agent can call, answered by `respond`.
struct MockTool: AgentTool {
    // MARK: - Nested types

    /// Thrown by a tool's `respond` to report a failure the way a real tool would.
    struct Failure: Error, CustomStringConvertible {
        let description: String

        init(_ description: String) {
            self.description = description
        }
    }

    // MARK: - Properties

    let id: String
    let definitions: [AgentToolDefinition]
    private let respond: @Sendable (JSONValue) throws -> AgentToolResult

    // MARK: - Init

    /// `parameters` names each argument and its JSON type; every one is required.
    init(
        _ name: String,
        description: String,
        parameters: KeyValuePairs<String, String> = [:],
        isReadOnly: Bool = true,
        respond: @escaping @Sendable (JSONValue) throws -> String
    ) {
        self.init(name, description: description, parameters: parameters, isReadOnly: isReadOnly, results: { arguments in
            AgentToolResult(text: try respond(arguments))
        })
    }

    private init(
        _ name: String,
        description: String,
        parameters: KeyValuePairs<String, String>,
        isReadOnly: Bool,
        results: @escaping @Sendable (JSONValue) throws -> AgentToolResult
    ) {
        self.id = name
        self.definitions = [
            AgentToolDefinition(
                name: name,
                description: description,
                parameters: Self.schema(parameters),
                isReadOnly: isReadOnly
            )
        ]
        self.respond = results
    }

    /// A tool whose answers can carry images and files as well as text.
    static func returning(
        _ name: String,
        description: String,
        parameters: KeyValuePairs<String, String> = [:],
        isReadOnly: Bool = true,
        result: @escaping @Sendable (JSONValue) throws -> AgentToolResult
    ) -> MockTool {
        MockTool(name, description: description, parameters: parameters, isReadOnly: isReadOnly, results: result)
    }

    /// A tool that answers every call with `output`.
    init(
        _ name: String,
        description: String,
        parameters: KeyValuePairs<String, String> = [:],
        isReadOnly: Bool = true,
        output: String
    ) {
        self.init(name, description: description, parameters: parameters, isReadOnly: isReadOnly) { _ in output }
    }

    // MARK: - AgentTool

    func callResult(name: String, arguments: JSONValue) async throws -> AgentToolResult {
        try respond(arguments)
    }

    func call(name: String, arguments: JSONValue) async throws -> String {
        try respond(arguments).text
    }

    // MARK: - Helpers

    private static func schema(_ parameters: KeyValuePairs<String, String>) -> JSONValue {
        var properties: [String: JSONValue] = [:]
        for (name, type) in parameters {
            properties[name] = .object(["type": .string(type)])
        }
        return .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(parameters.map { .string($0.key) })
        ])
    }
}
