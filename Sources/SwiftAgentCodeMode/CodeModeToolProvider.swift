import Foundation
import SwiftAgent

/// Gives an agent Code Mode over another provider's tools: the agent writes OCaml scripts that call those tools, and
/// gets back only what the script printed.
///
/// Wrap each agent's provider in its own `CodeModeToolProvider`, so each agent has its own settings and runs:
///
/// ```swift
/// let provider = CodeModeToolProvider(
///     base: StaticAgentToolProvider(systemPrompt: prompt, tools: tools),
///     configuration: CodeModeConfiguration(exposure: .replacing(except: ["read_file"]), scriptable: .all)
/// )
/// try await AgentLoop.runConversationalTurn(context: context, userPrompt: prompt, model: model,
///                                           connection: connection, llm: client, provider: provider)
/// await provider.engine.configure(.off)   // the agent calls its tools directly from its next step
/// ```
///
/// Scripts call the base provider's `executeResult`, so anything it can run, local tools or tools from another
/// service, can be called from a script. A result whose text starts with `ERROR` reaches the script as
/// `Portal.Tool_error`.
public struct CodeModeToolProvider: AgentToolProvider {
    public let base: any AgentToolProvider
    public let engine: CodeModeEngine

    public init(base: any AgentToolProvider, engine: CodeModeEngine) {
        self.base = base
        self.engine = engine
    }

    /// A provider with an engine of its own, which runs scripts with the runner built with this package.
    public init(base: any AgentToolProvider, configuration: CodeModeConfiguration = CodeModeConfiguration()) {
        self.init(base: base, engine: CodeModeEngine(configuration: configuration))
    }

    public func systemPrompt() async -> String {
        await base.systemPrompt()
    }

    public func context() async -> AgentContext {
        await base.context()
    }

    public func availableTools() async -> [AgentToolDefinition] {
        await engine.tools(offering: await base.availableTools())
    }

    public func availableSkills() async -> [AgentSkill] {
        let own = await base.availableSkills()
        let ids = Set(own.map(\.id))
        return own + (await engine.skills()).filter { !ids.contains($0.id) }
    }

    public func execute(name: String, arguments: JSONValue) async throws -> String {
        try await executeResult(name: name, arguments: arguments).text
    }

    public func executeResult(name: String, arguments: JSONValue) async throws -> AgentToolResult {
        if await engine.handles(name) {
            let base = base
            let tools = await base.availableTools()
            let invoke: CodeModeInvoke = { name, arguments in
                try await base.executeResult(name: name, arguments: arguments)
            }
            if let result = await engine.handle(name, arguments: arguments, base: tools, invoke: invoke) {
                return result
            }
        }
        return try await base.executeResult(name: name, arguments: arguments)
    }
}
