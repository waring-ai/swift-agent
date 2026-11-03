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

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }

    public var chatTool: ChatTool {
        ChatTool(function: FunctionDef(name: name, description: description, parameters: parameters))
    }
}

/// An individual tool or group of functions that an agent can invoke.
public protocol AgentTool: Sendable {
    var id: String { get }
    var definitions: [AgentToolDefinition] { get async }
    func call(name: String, arguments: JSONValue) async throws -> String
}

/// A dynamic tool provider consulted on every turn of an agent loop.
///
/// Re-querying `systemPrompt()`, `availableTools()`, and `availableSkills()` on each
/// iteration allows an agent (such as the Workbench Companion) to call a navigation
/// tool like `open_project` and immediately see the new view's tools, skills, and
/// updated system state on its very next step.
public protocol AgentToolProvider: Sendable {
    func systemPrompt() async -> String
    func availableTools() async -> [AgentToolDefinition]
    func availableSkills() async -> [AgentSkill]
    func execute(name: String, arguments: JSONValue) async throws -> String
}

public extension AgentToolProvider {
    func availableSkills() async -> [AgentSkill] {
        []
    }
}

/// A static composition of `AgentTool` and `AgentSkill` instances conforming to `AgentToolProvider`.
public struct StaticAgentToolProvider: AgentToolProvider {
    public var baseSystemPrompt: String
    public var tools: [any AgentTool]
    public var skills: [AgentSkill]

    public init(systemPrompt: String, tools: [any AgentTool], skills: [AgentSkill] = []) {
        self.baseSystemPrompt = systemPrompt
        self.tools = tools
        self.skills = skills
    }

    public func systemPrompt() async -> String {
        baseSystemPrompt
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
        if name == AgentSkill.loadToolName, !skills.isEmpty {
            return try await AgentSkillTool(skills: skills).call(name: name, arguments: arguments)
        }
        for tool in tools {
            let defs = await tool.definitions
            if defs.contains(where: { $0.name == name }) {
                return try await tool.call(name: name, arguments: arguments)
            }
        }
        return "ERROR: \(name) is not an available tool."
    }
}
