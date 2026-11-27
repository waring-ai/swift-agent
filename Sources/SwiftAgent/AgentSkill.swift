//
//  AgentSkill.swift
//  SwiftAgent
//
//  Configurable skills for agents using progressive disclosure.
//  Configured skills are advertised in the agent's system prompt as a compact
//  catalogue (id, name, description), and the agent loads the full instructions
//  on demand via the `load_skill` tool when a task calls for that skill.
//

import Foundation

/// A reusable domain skill that can be configured on an agent.
public struct AgentSkill: Identifiable, Codable, Sendable, Equatable {
    /// Stable identifier used when invoking `load_skill` (e.g. `"build-workflow"`).
    public var id: String
    /// Human-readable display title (e.g. `"Building Workflows in Workbench"`).
    public var name: String
    /// Short description of what the skill teaches and when the agent should load it.
    public var description: String
    /// Full Markdown instructions returned when the agent calls `load_skill`.
    public var instructions: String

    public init(id: String, name: String, description: String, instructions: String) {
        self.id = id
        self.name = name
        self.description = description
        self.instructions = instructions
    }

    /// The canonical tool name used for on-demand skill loading.
    public static let loadToolName = "load_skill"

    /// Renders the progressive-disclosure skill catalogue section for an agent's
    /// system prompt. Returns an empty string when `skills` is empty.
    public static func systemPromptSection(for skills: [AgentSkill]) -> String {
        guard !skills.isEmpty else { return "" }
        var lines: [String] = [
            "AVAILABLE SKILLS:",
            "You have access to the following specialized skills. Each skill provides detailed domain instructions and best practices.",
            "Before performing a task covered by a skill, call `\(loadToolName)` with its `skill` id to load its full instructions:",
            ""
        ]
        for skill in skills {
            lines.append("- `\(skill.id)` (\(skill.name)): \(skill.description)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Built-in `AgentTool` that exposes `load_skill` for a set of configured `AgentSkill`s.
public struct AgentSkillTool: AgentTool {
    public let id = "skill_loader"
    public let skills: [AgentSkill]
    private let byID: [String: AgentSkill]

    public init(skills: [AgentSkill]) {
        self.skills = skills
        var map: [String: AgentSkill] = [:]
        for skill in skills where map[skill.id] == nil {
            map[skill.id] = skill
        }
        self.byID = map
    }

    public var definitions: [AgentToolDefinition] {
        guard !skills.isEmpty else { return [] }
        let ids = skills.map(\.id)
        let summary = skills.map { "\($0.id) (\($0.name))" }.joined(separator: ", ")
        let schema: JSONValue = .object([
            "type": .string("object"),
            "properties": .object([
                "skill": .object([
                    "type": .string("string"),
                    "enum": .array(ids.map { .string($0) }),
                    "description": .string("The id of the skill to load. Available skills: \(summary).")
                ])
            ]),
            "required": .array([.string("skill")])
        ])
        return [
            AgentToolDefinition(
                name: AgentSkill.loadToolName,
                description: "Load the full instructions for one of your configured skills (\(ids.joined(separator: ", "))). Call this before performing a task covered by that skill.",
                parameters: schema
            )
        ]
    }

    public func call(name: String, arguments: JSONValue) async throws -> String {
        try await call(name: name, arguments: arguments, alreadyLoaded: [])
    }

    /// Answers `load_skill` like `call(name:arguments:)`, except that a skill whose id is in `alreadyLoaded` is
    /// not sent again: the agent is pointed at the copy it already has, which saves resending the whole text.
    public func call(name: String, arguments: JSONValue, alreadyLoaded: Set<String>) async throws -> String {
        guard name == AgentSkill.loadToolName else {
            return "Error: unknown skill tool '\(name)'."
        }
        let requested = arguments["skill"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !requested.isEmpty else {
            let valid = skills.map(\.id).joined(separator: ", ")
            return "Error: `skill` is required. Available skills: \(valid)."
        }
        if let match = byID[requested] ?? skills.first(where: { $0.id.lowercased() == requested.lowercased() || $0.name.lowercased() == requested.lowercased() }) {
            if alreadyLoaded.contains(match.id) {
                return """
                The skill `\(match.id)` is already loaded: its instructions are in the result of your earlier \
                \(AgentSkill.loadToolName) call in this conversation. Follow them from there.
                """
            }
            return """
            \(Self.header(for: match))
            \(match.description)

            \(match.instructions)
            """
        }
        let valid = skills.map(\.id).joined(separator: ", ")
        return "Error: unknown skill '\(requested)'. Available skills: \(valid)."
    }

    /// The ids of the skills whose full instructions `messages` still hold, as `load_skill` results. A result a
    /// summary folded away, or that masking replaced, no longer counts, so the skill can be loaded again.
    public static func loadedSkillIDs(in messages: [ChatMessage]) -> Set<String> {
        var ids: Set<String> = []
        for message in messages where message.role == "tool" && message.name == AgentSkill.loadToolName {
            guard let content = message.content,
                  let firstLine = content.split(separator: "\n", maxSplits: 1).first,
                  firstLine.hasPrefix("# Skill: "),
                  firstLine.hasSuffix("`)"),
                  let open = firstLine.range(of: "(`", options: .backwards)
            else { continue }
            ids.insert(String(firstLine[open.upperBound..<firstLine.index(firstLine.endIndex, offsetBy: -2)]))
        }
        return ids
    }

    /// The first line of a loaded skill's text, which `loadedSkillIDs(in:)` reads the id back from.
    private static func header(for skill: AgentSkill) -> String {
        "# Skill: \(skill.name) (`\(skill.id)`)"
    }
}
