import Foundation
import SwiftAgent
import Testing
@testable import SwiftAgentCodeMode

// MARK: - Schemas

let stringSchema: JSONValue = .object(["type": .string("string")])
let integerSchema: JSONValue = .object(["type": .string("integer")])
let nullableStringSchema: JSONValue = .object(["type": .array([.string("string"), .string("null")])])

func objectSchema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
    .object([
        "type": .string("object"),
        "properties": .object(properties),
        "required": .array(required.map { .string($0) }),
    ])
}

func tool(
    _ name: String,
    _ properties: [String: JSONValue],
    required: [String] = [],
    description: String = "",
    source: String? = nil,
    isReadOnly: Bool = false,
    outputSchema: JSONValue? = nil
) -> AgentToolDefinition {
    AgentToolDefinition(
        name: name,
        description: description,
        parameters: objectSchema(properties, required: required),
        isReadOnly: isReadOnly,
        outputSchema: outputSchema,
        source: source
    )
}

/// The runner built beside the tests; tests that run scripts are skipped without it.
let codeRuntime: ProcessCodeRunner? = ProcessCodeRunner.bundled()

// MARK: - Tools

/// "GitHub" and "Jira" tools that answer from fixtures and record what was called.
final class FixtureTools: AgentTool, @unchecked Sendable {
    let id = "fixtures"
    private let lock = NSLock()
    private var calls: [String] = []
    private var extra: [AgentToolDefinition] = []

    var invoked: [String] { lock.withLock { calls } }

    var definitions: [AgentToolDefinition] {
        get async {
            let base = [
                tool("github__search_issues", ["query": stringSchema, "limit": integerSchema], required: ["query"],
                     description: "Search issues", isReadOnly: true),
                tool("github__get_issue", ["number": integerSchema], required: ["number"], description: "Read one issue",
                     isReadOnly: true),
                tool("github__close_issue", ["number": integerSchema], required: ["number"], description: "Close an issue"),
                tool("github__slow", [:], description: "Takes a long time", isReadOnly: true),
                tool("github__picture", [:], description: "Draws a picture", isReadOnly: true),
                tool("github__get_repo", ["name": stringSchema], description: "Read a repository", isReadOnly: true,
                     outputSchema: Self.repoSchema),
                tool("jira__find", ["query": stringSchema], required: ["query"], description: "Find tickets",
                     source: "Jira", isReadOnly: true),
            ]
            let replaced = Set(lock.withLock { extra }.map(\.name))
            return base.filter { !replaced.contains($0.name) } + lock.withLock { extra }
        }
    }

    /// Replaces or adds definitions, such as a tool with a different schema.
    func define(_ definitions: [AgentToolDefinition]) {
        lock.withLock { extra = definitions }
    }

    func call(name: String, arguments: JSONValue) async throws -> String {
        try await callResult(name: name, arguments: arguments).text
    }

    func callResult(name: String, arguments: JSONValue) async throws -> AgentToolResult {
        let local = name.components(separatedBy: "__").last ?? name
        lock.withLock { calls.append(local) }
        switch local {
        case "search_issues":
            return #"{"items":[{"number":12,"title":"Crash on launch"},{"number":15,"title":"Crash in sync"}]}"#
        case "get_issue":
            let number = arguments["number"]?.doubleValue.map { Int($0) } ?? 0
            // Later issues answer first, so batch results must be put back in order.
            if number == 12 {
                try await Task.sleep(nanoseconds: 300_000_000)
            }
            return "{\"number\":\(number),\"state\":\"open\"}"
        case "close_issue":
            return "ERROR: Permission denied"
        case "slow":
            try await Task.sleep(nanoseconds: 30_000_000_000)
            return "done"
        case "picture":
            return .image(Data([1, 2, 3]), mimeType: "image/png", caption: "A picture.")
        case "find":
            return #"{"tickets":[]}"#
        case "get_repo":
            return #"{"id":3000000000,"name":"portal","stars":12,"topics":["swift","ocaml"],"owner":{"login":"jw"},"license":null,"type":"public"}"#
        default:
            return "ERROR: unknown tool"
        }
    }

    /// A result type: an id past 32 bits, a bounded int, a list, a nested record, a nullable field and a keyword name.
    static let repoSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "id": .object(["type": .string("integer")]),
            "name": .object(["type": .string("string")]),
            "stars": .object(["type": .string("integer"), "minimum": .int(0), "maximum": .int(1_000_000)]),
            "topics": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
            "owner": .object([
                "type": .string("object"),
                "properties": .object(["login": .object(["type": .string("string")])]),
                "required": .array([.string("login")]),
            ]),
            "license": .object(["type": .array([.string("string"), .string("null")])]),
            "type": .object(["type": .string("string")]),
        ]),
        "required": .array(["id", "name", "stars", "topics", "owner", "license", "type"].map { .string($0) }),
    ])
}

/// An agent with Code Mode over `FixtureTools`.
struct CodeModeHarness {
    let tools = FixtureTools()
    let provider: CodeModeToolProvider

    init(configuration: CodeModeConfiguration = CodeModeConfiguration(), runner: (any CodeScriptRunner)? = codeRuntime) {
        let base = StaticAgentToolProvider(systemPrompt: "You help.", tools: [tools])
        provider = CodeModeToolProvider(base: base, engine: CodeModeEngine(configuration: configuration, runner: runner))
    }

    var invoked: [String] { tools.invoked }

    func call(_ tool: CodeModeMetaTool, _ arguments: [String: JSONValue]) async throws -> AgentToolResult {
        let names = await provider.engine.configuration.names
        return try await provider.executeResult(name: names.name(of: tool), arguments: .object(arguments))
    }

    func run(_ code: String, timeout: Int? = nil) async throws -> (text: String, isError: Bool) {
        var arguments: [String: JSONValue] = ["code": .string(code)]
        if let timeout {
            arguments["timeout_seconds"] = .int(timeout)
        }
        let result = try await call(.runOCaml, arguments)
        return (result.text, result.text.hasPrefix("ERROR"))
    }

    func lastRun() async throws -> CodeRunRecord {
        try #require(await provider.engine.run(id: "last"))
    }
}

/// A runner that is never started, for tests that only list tools.
struct UnusedCodeRunner: CodeScriptRunner {
    func start() async throws -> any CodeRunnerConnection {
        throw CodeModeError("Not used.")
    }
}
