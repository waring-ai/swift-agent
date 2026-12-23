//
//  ScenarioHeader.swift
//  SwiftAgentGallery
//

import SwiftAgent
import SwiftUI

/// A scenario's title, what it demonstrates, and the facts of its latest run.
struct ScenarioHeader: View {
    @ObservedObject var session: ScenarioSession

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: scenario.systemImage)
                .font(.title)
                .foregroundStyle(.tint)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 6) {
                Text(scenario.title)
                    .font(.title2.weight(.semibold))
                // A line limit rather than fixedSize: the split view measures columns at narrow widths, and a
                // fixed-size paragraph measured there reports a height that pushes the whole window's content off-screen.
                Text(scenario.summary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1...4)
                ScrollView(.horizontal, showsIndicators: false) {
                    facts
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
    }

    // MARK: - Parts

    private var facts: some View {
        HStack(spacing: 6) {
            GalleryTag(text: scenario.category.rawValue, systemImage: "folder")
            GalleryTag(text: plural(scenario.turnCount, "turn"), systemImage: "arrow.turn.down.right")
            ForEach(Array(models), id: \.self) { model in
                GalleryTag(text: model, systemImage: "cpu")
            }
            ForEach(Array(compactions), id: \.self) { compaction in
                GalleryTag(text: compaction, systemImage: "rectangle.compress.vertical")
            }
            GalleryTag(text: plural(session.store.exchanges.count, "request"), systemImage: "arrow.up.arrow.down")
            GalleryTag(text: session.totalCost.formatted(.currency(code: "USD").precision(.fractionLength(4))),
                       systemImage: "dollarsign.circle")
        }
        .fixedSize()
    }

    // MARK: - Helpers

    private var scenario: MockScenario { session.scenario }

    private var models: [String] {
        unique(scenario.agents.map(\.model))
    }

    private var compactions: [String] {
        unique(scenario.agents.map(\.compaction.galleryName))
    }

    private func unique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { seen.insert($0).inserted }
    }

    private func plural(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }
}

/// A small capsule naming one fact about a scenario.
struct GalleryTag: View {
    let text: String
    let systemImage: String

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.quaternary, in: Capsule())
    }
}

// MARK: - Previews

#Preview("Scenario header") {
    let session = ScenarioSession(scenario: .llmSummary)
    session.start()
    return ScenarioHeader(session: session)
        .frame(width: 800)
        .padding(.bottom, 12)
}
