//
//  AgentTool.swift
//  SwiftAgent
//
//  Interfaces for tools and dynamic tool providers that can be implemented
//  in Workbench or WorkflowRuntime and invoked by an agent.
//

import Foundation

/// A single tool function definition advertised to the LLM.
public struct AgentToolDefinition: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var description: String
    public var parameters: JSONValue
    /// Whether calling the tool leaves everything as it was, so calls to it can run at the same time as other
    /// read-only calls. A turn run with `maxConcurrentToolCalls` above 1 runs a round's consecutive read-only calls
    /// together; any other call runs on its own, after the calls before it and before the calls after it. It isn't
    /// sent to the model.
    public var isReadOnly: Bool
    /// The JSON Schema of what the tool returns, when it returns JSON of a known shape. Code Mode turns it into typed
    /// results for scripts. It isn't sent to the model.
    public var outputSchema: JSONValue?
    /// The name of the service or app the tool belongs to, such as "GitHub", for grouping tools that don't carry it in
    /// a `source__tool` name. It isn't sent to the model.
    public var source: String?

    public init(
        name: String,
        description: String,
        parameters: JSONValue,
        isReadOnly: Bool = false,
        outputSchema: JSONValue? = nil,
        source: String? = nil
    ) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.isReadOnly = isReadOnly
        self.outputSchema = outputSchema
        self.source = source
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decode(String.self, forKey: .description)
        parameters = try container.decode(JSONValue.self, forKey: .parameters)
        // Definitions encoded before the flag existed decode as tools that may change things.
        isReadOnly = try container.decodeIfPresent(Bool.self, forKey: .isReadOnly) ?? false
        outputSchema = try container.decodeIfPresent(JSONValue.self, forKey: .outputSchema)
        source = try container.decodeIfPresent(String.self, forKey: .source)
    }

    public var chatTool: ChatTool {
        ChatTool(function: FunctionDef(name: name, description: description, parameters: parameters))
    }
}

/// An individual tool or group of functions that an agent can invoke.
///
/// A tool that returns only text implements `call`. A tool that returns images or files, such as a screenshot,
/// implements `callResult` as well, and answers `call` with the result's `text` for callers that read only text:
///
/// ```swift
/// func callResult(name: String, arguments: JSONValue) async throws -> AgentToolResult {
///     .image(try await capture(), mimeType: "image/png", caption: "The window as it is now.")
/// }
///
/// func call(name: String, arguments: JSONValue) async throws -> String {
///     try await callResult(name: name, arguments: arguments).text
/// }
/// ```
public protocol AgentTool: Sendable {
    var id: String { get }
    var definitions: [AgentToolDefinition] { get async }
    /// What the call returns, as text.
    func call(name: String, arguments: JSONValue) async throws -> String
    /// What the call returns, with any images or files; by default `call`'s text. The agent loop sends this.
    func callResult(name: String, arguments: JSONValue) async throws -> AgentToolResult
}

public extension AgentTool {
    func callResult(name: String, arguments: JSONValue) async throws -> AgentToolResult {
        AgentToolResult(text: try await call(name: name, arguments: arguments))
    }
}

/// A dynamic tool provider consulted on every turn of an agent loop.
///
/// Re-querying `systemPrompt()`, `availableTools()`, and `availableSkills()` on each
/// iteration allows an agent (such as the Workbench Companion) to call a navigation
/// tool like `open_project` and immediately see the new view's tools, skills, and
/// updated system state on its very next step.
///
/// `context()` is the system prompt as its sections, which the loop renders
/// and describes in each request's metadata; by default it is
/// `systemPrompt()` as one literal section. A provider that builds its
/// prompt from sections implements `context()`, and returns
/// `await context().render()` from `systemPrompt()` for callers that want the
/// text alone.
public protocol AgentToolProvider: Sendable {
    func systemPrompt() async -> String
    func context() async -> AgentContext
    func availableTools() async -> [AgentToolDefinition]
    func availableSkills() async -> [AgentSkill]
    /// What the tool returns, as text.
    func execute(name: String, arguments: JSONValue) async throws -> String
    /// What the tool returns, with any images or files; by default `execute`'s text. The agent loop calls this, so
    /// a provider whose tools return images implements it, and answers `execute` with the result's `text`.
    func executeResult(name: String, arguments: JSONValue) async throws -> AgentToolResult
}

/// Thrown by `AgentToolProvider.execute` when the tool it was asked to run has gone away, for instance because the
/// server hosting it stopped. The loop reports this to the model and withdraws the tool for the rest of the turn, even
/// while `availableTools()` still lists it, so the model stops calling it.
public struct AgentToolUnavailableError: Error, Sendable, CustomStringConvertible {
    public var name: String
    public var reason: String?

    public init(name: String, reason: String? = nil) {
        self.name = name
        self.reason = reason
    }

    public var description: String {
        "Tool '\(name)' is no longer available" + (reason.map { ": \($0)" } ?? ".")
    }
}

public extension AgentToolProvider {
    func context() async -> AgentContext {
        AgentContext(literal: await systemPrompt())
    }

    func availableSkills() async -> [AgentSkill] {
        []
    }

    func executeResult(name: String, arguments: JSONValue) async throws -> AgentToolResult {
        AgentToolResult(text: try await execute(name: name, arguments: arguments))
    }
}

/// A static composition of `AgentTool` and `AgentSkill` instances conforming to `AgentToolProvider`.
public struct StaticAgentToolProvider: AgentToolProvider {
    public var baseContext: AgentContext
    public var tools: [any AgentTool]
    public var skills: [AgentSkill]

    public var baseSystemPrompt: String {
        get { baseContext.render() }
        set { baseContext = AgentContext(literal: newValue) }
    }

    public init(systemPrompt: String, tools: [any AgentTool], skills: [AgentSkill] = []) {
        self.init(context: AgentContext(literal: systemPrompt), tools: tools, skills: skills)
    }

    public init(context: AgentContext, tools: [any AgentTool], skills: [AgentSkill] = []) {
        self.baseContext = context
        self.tools = tools
        self.skills = skills
    }

    public func systemPrompt() async -> String {
        baseContext.render()
    }

    public func context() async -> AgentContext {
        baseContext
    }

    public func availableSkills() async -> [AgentSkill] {
        skills
    }

    public func availableTools() async -> [AgentToolDefinition] {
        var defs: [AgentToolDefinition] = []
        for tool in tools {
            let toolDefs = await tool.definitions
            defs.append(contentsOf: toolDefs)
        }
        return defs
    }

    public func execute(name: String, arguments: JSONValue) async throws -> String {
        try await executeResult(name: name, arguments: arguments).text
    }

    public func executeResult(name: String, arguments: JSONValue) async throws -> AgentToolResult {
        if name == AgentSkill.loadToolName, !skills.isEmpty {
            return AgentToolResult(text: try await AgentSkillTool(skills: skills).call(name: name, arguments: arguments))
        }
        for tool in tools {
            let defs = await tool.definitions
            if defs.contains(where: { $0.name == name }) {
                return try await tool.callResult(name: name, arguments: arguments)
            }
        }
        return AgentToolResult(text: "ERROR: \(name) is not an available tool.")
    }
}
