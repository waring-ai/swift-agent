//
//  MockScenario.swift
//  SwiftAgentGallery
//
//  A mocked conversation the gallery can show: what it demonstrates, and the
//  steps that produce it when run through the agent loop.
//

/// A named, scripted conversation.
struct MockScenario: Identifiable, Sendable {
    // MARK: - Nested types

    /// The sidebar group a scenario is listed under.
    enum Category: String, CaseIterable, Sendable {
        case basics = "Basics"
        case tools = "Tools"
        case prompt = "Prompt"
        case compaction = "Compaction"
        case failures = "Failures"
        case agents = "Multiple agents"
    }

    // MARK: - Properties

    let id: String
    let title: String
    /// What the scenario shows, and where in the inspector to look for it.
    let summary: String
    let category: Category
    let systemImage: String
    let steps: [MockStep]

    // MARK: - Reading

    /// The agents that take part, in order of their first step.
    var agents: [MockAgent] {
        var seen: Set<String> = []
        return steps.map(\.agent).filter { seen.insert($0.identity.id).inserted }
    }

    var turnCount: Int {
        steps.filter {
            if case .turn = $0 { return true }
            return false
        }.count
    }
}
