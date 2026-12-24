//
//  AgentDelegation.swift
//  SwiftAgent
//
//  Lets an agent hand tasks to helpers that work at the same time and report
//  back. The loop answers the `delegate` tool itself, so a provider needs no
//  tool of its own for it.
//

import Foundation

/// Lets an agent give separate tasks to helpers that work at the same time, and wait for their reports.
///
/// Pass one to `AgentLoop.runConversationalTurn` and the turn offers the `delegate` tool. Each helper is an agent of its
/// own: it starts with an empty conversation, gets the agent's prompt, tools and skills, and only its last message comes
/// back. It can't delegate further, and unless its task says it may edit, it gets only the tools marked read-only
/// (`AgentToolDefinition.isReadOnly`).
///
/// Helpers belong to the turn. Their spend counts towards its spend and budget, stopping it stops them, and
/// `AgentLoopObserver.onDelegation` reports what they do as they do it.
///
/// ```swift
/// try await AgentLoop.runConversationalTurn(context: context, userPrompt: prompt, model: model,
///                                           connection: connection, llm: client, provider: provider,
///                                           delegation: AgentDelegation())
/// ```
public struct AgentDelegation: Sendable {
    // MARK: - Nested types

    /// Gives the provider a helper works with, from its task and the provider of the agent it helps.
    public typealias HelperProvider = @Sendable (DelegatedTask, any AgentToolProvider) async -> any AgentToolProvider

    // MARK: - Properties

    /// The name of the tool the loop offers and answers.
    public static let toolName = "delegate"

    /// When and how to delegate, for the agent's prompt. Add what is particular to the app to the default.
    public static let defaultGuidance = """
        ## Helpers
        \(toolName) gives tasks to helpers that work at the same time. Use it when work splits into parts that don't \
        depend on each other, and for reading that would fill this conversation. Do small or connected work yourself.
        - A helper sees nothing of this conversation, only its instructions and what its tools show it. Tell it what \
        to report.
        - Give each helper its own things to change, and make changes that others build on yourself first.
        - Check what helpers changed, as you would your own work, before you say it is done.
        """

    /// How many tasks one call can hold; each gets a helper, and all of them work at once.
    public var maxTasks: Int
    /// How many rounds a helper gets. One that uses them all is asked to report what it has.
    public var maxRounds: Int
    /// The model helpers use; the agent's own when nil.
    public var model: String?
    /// How helpers compact their conversations; as the agent does when nil.
    public var compaction: (any AgentContextCompactor)?
    /// Added to the agent's prompt as a section.
    public var guidance: String
    /// Added to each helper's prompt, after what every helper is told.
    public var helperGuidance: String?
    /// Gives each helper its provider, such as one with state of its own; the agent's own provider when nil. A helper
    /// that may not edit is still offered only the read-only tools of the provider this returns.
    public var helperProvider: HelperProvider?
    /// Called as each helper finishes or fails with its record and whole conversation, which nothing else keeps.
    public var onTranscript: (@Sendable (DelegatedRun, AgentContext) async -> Void)?

    // MARK: - Init

    public init(
        maxTasks: Int = 4,
        maxRounds: Int = 40,
        model: String? = nil,
        compaction: (any AgentContextCompactor)? = nil,
        guidance: String = Self.defaultGuidance,
        helperGuidance: String? = nil,
        helperProvider: HelperProvider? = nil,
        onTranscript: (@Sendable (DelegatedRun, AgentContext) async -> Void)? = nil
    ) {
        self.maxTasks = max(1, maxTasks)
        self.maxRounds = max(1, maxRounds)
        self.model = model
        self.compaction = compaction
        self.guidance = guidance
        self.helperGuidance = helperGuidance
        self.helperProvider = helperProvider
        self.onTranscript = onTranscript
    }

    // MARK: - Prompt

    var guidanceSection: ContextSection {
        ContextSection(id: "delegation", kind: .instructions, title: "Helpers", stability: .fixed, text: guidance)
    }

    // MARK: - Tool

    var definition: AgentToolDefinition {
        AgentToolDefinition(
            name: Self.toolName,
            description: """
                Give up to \(maxTasks) separate tasks to helpers that work at the same time, and get their reports once \
                all are done. A helper sees nothing of this conversation.
                """,
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "tasks": .object([
                        "type": .string("array"),
                        "minItems": .int(1),
                        "maxItems": .int(maxTasks),
                        "items": Self.taskSchema,
                    ]),
                ]),
                "required": .array([.string("tasks")]),
            ])
        )
    }

    private static let taskSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "title": .object([
                "type": .string("string"),
                "description": .string("A few words that name the task."),
            ]),
            "instructions": .object([
                "type": .string("string"),
                "description": .string(
                    "All the helper needs: what to do, to what by name, what is already decided, and what to report."
                ),
            ]),
            "can_edit": .object([
                "type": .string("boolean"),
                "description": .string("Whether it may change things. Defaults to false: it only reads."),
            ]),
        ]),
        "required": .array([.string("title"), .string("instructions")]),
    ])
}
