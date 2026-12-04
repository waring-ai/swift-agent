//
//  ContextSectionDetail.swift
//  SwiftAgentUI
//
//  One prompt section in full: its text as rendered with each parameter's
//  value marked where it landed, the template it came from, and the
//  parameters bound to it, including any the template never uses.
//

import SwiftAgent
import SwiftUI

/// A prompt section's rendered text, template and parameters.
public struct ContextSectionDetail: View {
    private enum Mode: String, CaseIterable, Identifiable {
        case rendered = "Rendered"
        case template = "Template"

        var id: Self { self }
    }

    private let section: ContextSection

    @Environment(\.contextMeasure) private var measure
    @State private var mode = Mode.rendered

    public init(section: ContextSection) {
        self.section = section
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if section.template != nil {
                    Picker("Show", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                InspectorGroup(title: mode == .rendered ? "Text" : "Template", trailing: measure.format(measure.size(of: shownText))) {
                    if mode == .rendered {
                        HighlightedText(text: section.text, highlights: highlights)
                    } else {
                        ExpandableText(text: section.template?.text ?? "", limit: 6_000, isMonospaced: true)
                    }
                }
                if !section.parameters.isEmpty {
                    parameters
                }
            }
            .padding()
        }
    }

    // MARK: - Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(section.title ?? section.id)
                .font(.title3.weight(.semibold))
            HStack(spacing: 6) {
                InspectorBadge(text: section.kind.rawValue, color: ContextPalette.color(for: section.kind))
                if let stability = section.stability {
                    InspectorBadge(text: stability.label, color: .secondary, systemImage: "clock.arrow.circlepath")
                }
                if let template = section.template {
                    InspectorBadge(
                        text: template.key + (template.version.map { " @ \($0)" } ?? ""),
                        color: .secondary,
                        systemImage: "doc.text"
                    )
                }
                Text(section.id)
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
            }
        }
    }

    private var parameters: some View {
        let unused = Set(section.unreferencedParameters.map(\.name))
        return InspectorGroup(title: "Parameters", trailing: "\(section.parameters.count)") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(Array(section.parameters.enumerated()), id: \.offset) { index, parameter in
                    GridRow {
                        HStack(spacing: 6) {
                            ColorDot(color: color(forParameter: parameter.name))
                            Text(parameter.name)
                                .font(.callout.monospaced())
                        }
                        Text(parameter.items.map { "\($0) items" } ?? "")
                            .foregroundStyle(.secondary)
                        Text(measure.format(measure.size(of: parameter.value)))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        if unused.contains(parameter.name) {
                            InspectorBadge(text: "Not in template", color: .orange)
                        } else {
                            Text("")
                        }
                    }
                    .font(.callout)
                }
            }
        }
    }

    // MARK: - Helpers

    private var shownText: String {
        mode == .rendered ? section.text : section.template?.text ?? ""
    }

    private var highlights: [TextHighlight] {
        section.placements.map {
            TextHighlight(start: $0.start, length: $0.length, color: color(forParameter: $0.name), label: $0.name)
        }
    }

    private func color(forParameter name: String) -> Color {
        let index = section.parameters.firstIndex { $0.name == name } ?? 0
        return ContextPalette.parameters[index % ContextPalette.parameters.count]
    }
}

// MARK: - Previews

#Preview("Template section") {
    ContextSectionDetail(section: InspectorSamples.context.sections[1])
        .frame(width: 560, height: 480)
}
