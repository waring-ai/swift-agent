//
//  HelperToolProvider.swift
//  SwiftAgent
//
//  A helper's prompt and tools: another provider's, with what every helper is
//  told added and what it may not use left out.
//

import Foundation

struct HelperToolProvider: AgentToolProvider {
    // MARK: - Properties

    let base: any AgentToolProvider
    let canEdit: Bool
    let maxRounds: Int
    var guidance: String?
    /// Whether the helper has used its rounds, so any call it still makes is refused.
    var isOutOfRounds = false

    // MARK: - AgentToolProvider

    func systemPrompt() async -> String {
        await context().render()
    }

    func context() async -> AgentContext {
        var context = await base.context()
        context.insertByStability(
            ContextSection(id: "helper", kind: .instructions, title: "Helper", stability: .session, text: brief)
        )
        return context
    }

    func availableTools() async -> [AgentToolDefinition] {
        await base.availableTools().filter { offers($0) }
    }

    func availableSkills() async -> [AgentSkill] {
        await base.availableSkills()
    }

    func execute(name: String, arguments: JSONValue) async throws -> String {
        try await executeResult(name: name, arguments: arguments).text
    }

    func executeResult(name: String, arguments: JSONValue) async throws -> AgentToolResult {
        if isOutOfRounds {
            return "ERROR: You have no rounds left, so the tool was not run. Reply with your report."
        }
        return try await base.executeResult(name: name, arguments: arguments)
    }

    // MARK: - Helpers

    private func offers(_ tool: AgentToolDefinition) -> Bool {
        tool.name != AgentDelegation.toolName && (canEdit || tool.isReadOnly)
    }

    private var brief: String {
        let limits = canEdit
            ? "Change only what the task names: other helpers may be changing the rest right now."
            : "You can read and change nothing."
        let text = """
            ## Your part
            You are helping another agent with one task, which is the message you get. The person doesn't see you and \
            nobody can answer questions, so decide what is left open and say what you decided. \(limits)
            Your last message is your report to that agent, and all it gets: what you found or changed, with exact \
            names and values, and anything unfinished. You have \(maxRounds) rounds of tool calls; report before they \
            run out.
            """
        return [text, guidance].compactMap { $0 }.joined(separator: "\n\n")
    }
}
