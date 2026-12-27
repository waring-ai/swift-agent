//
//  GalleryCatalogue.swift
//  SwiftAgentGallery
//
//  Every scenario the gallery lists, in sidebar order. Add a new scenario to
//  its category's file and to this list.
//

enum GalleryCatalogue {
    static let scenarios: [MockScenario] = [
        .singleAnswer,
        .multiTurnChat,
        .longSession,
        .repositoryResearch,
        .parallelReads,
        .toolErrors,
        .imageResults,
        .codeMode,
        .skills,
        .promptAnatomy,
        .attachments,
        .observationMasking,
        .llmSummary,
        .searchableHistory,
        .selfManaged,
        .endpointFailures,
        .coordinatorAndHelpers,
        .delegation
    ]

    /// The scenarios of `category`, in sidebar order.
    static func scenarios(in category: MockScenario.Category) -> [MockScenario] {
        scenarios.filter { $0.category == category }
    }
}
