//
//  GallerySidebar.swift
//  SwiftAgentGallery
//

import SwiftUI

/// The chat playground, chat overlay and team workspace, the scenarios grouped by category, filtered by `query`, and any opened files.
struct GallerySidebar: View {
    @ObservedObject var gallery: GalleryStore
    @Binding var selection: GallerySelection?
    let query: String

    var body: some View {
        List(selection: $selection) {
            Section("Components") {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Chat playground")
                        Text("Talk to a demo agent")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "bubble.left.and.bubble.right")
                }
                .padding(.vertical, 2)
                .tag(GallerySelection.playground)
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Chat overlay")
                        Text("One agent over the window")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "rectangle.topthird.inset.filled")
                }
                .padding(.vertical, 2)
                .tag(GallerySelection.overlay)
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Team workspace")
                        Text("Floating panels over a team")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "rectangle.3.group")
                }
                .padding(.vertical, 2)
                .tag(GallerySelection.workspace)
            }
            ForEach(MockScenario.Category.allCases, id: \.self) { category in
                let scenarios = matching(in: category)
                if !scenarios.isEmpty {
                    Section(category.rawValue) {
                        ForEach(scenarios) { scenario in
                            ScenarioRow(scenario: scenario)
                                .tag(GallerySelection.scenario(scenario.id))
                        }
                    }
                }
            }
            if !gallery.opened.isEmpty {
                Section("Opened") {
                    ForEach(gallery.opened) { document in
                        Label(document.name, systemImage: "doc.text")
                            .lineLimit(1)
                            .tag(GallerySelection.opened(document.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func matching(in category: MockScenario.Category) -> [MockScenario] {
        let scenarios = gallery.scenarios.filter { $0.category == category }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return scenarios }
        return scenarios.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed) || $0.summary.localizedCaseInsensitiveContains(trimmed)
        }
    }
}

/// A scenario's icon, title and size in the sidebar.
struct ScenarioRow: View {
    let scenario: MockScenario

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(scenario.title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: scenario.systemImage)
        }
        .padding(.vertical, 2)
    }

    private var detail: String {
        let turns = scenario.turnCount == 1 ? "1 turn" : "\(scenario.turnCount) turns"
        let agents = scenario.agents.count
        return agents > 1 ? "\(turns) · \(agents) agents" : turns
    }
}

// MARK: - Previews

#Preview("Sidebar") {
    GallerySidebar(
        gallery: GalleryStore(opened: [GalleryFixtures.openedContext]),
        selection: .constant(.playground),
        query: ""
    )
    .frame(width: 280, height: 1_160)
}

#Preview("Sidebar, filtered") {
    GallerySidebar(gallery: GalleryStore(), selection: .constant(nil), query: "tool")
        .frame(width: 280, height: 480)
}
