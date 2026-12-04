//
//  PromptSectionsView.swift
//  SwiftAgentUI
//
//  The prompt as its sections, in the order they are rendered, beside the
//  selected section in full.
//

import SwiftAgent
import SwiftUI

/// A context's prompt sections listed in order, with the selected one shown in detail.
public struct PromptSectionsView: View {
    private let sections: [ContextSection]

    @Environment(\.contextMeasure) private var measure
    @State private var selectedID: String?

    public init(context: AgentContext) {
        self.sections = context.sections
    }

    public init(sections: [ContextSection]) {
        self.sections = sections
    }

    public var body: some View {
        if sections.isEmpty {
            InspectorEmptyState(title: "No prompt sections", systemImage: "text.alignleft")
        } else {
            InspectorSplit {
                ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                    SidebarRow(isSelected: index == selectedIndex) {
                        selectedID = section.id
                    } content: {
                        row(for: section)
                    }
                }
            } detail: {
                if let selectedIndex {
                    ContextSectionDetail(section: sections[selectedIndex])
                        .id(selectedIndex)
                }
            }
        }
    }

    // MARK: - Parts

    private func row(for section: ContextSection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ColorDot(color: ContextPalette.color(for: section.kind))
            VStack(alignment: .leading, spacing: 2) {
                Text(section.title ?? section.id)
                    .lineLimit(1)
                Text(section.kind.rawValue + (section.stability.map { " · \($0.rawValue)" } ?? ""))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text(section.text.isEmpty ? "empty" : measure.format(measure.size(of: section.text)))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(section.text.isEmpty ? .tertiary : .secondary)
        }
        .opacity(section.text.isEmpty ? 0.6 : 1)
    }

    // MARK: - Helpers

    /// The selected section, or the first when nothing is selected or the selection went away.
    private var selectedIndex: Int? {
        sections.firstIndex { $0.id == selectedID } ?? (sections.isEmpty ? nil : 0)
    }
}

// MARK: - Previews

#Preview("Prompt sections") {
    PromptSectionsView(context: InspectorSamples.context)
        .frame(width: 820, height: 520)
}
