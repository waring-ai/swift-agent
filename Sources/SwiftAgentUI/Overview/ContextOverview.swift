//
//  ContextOverview.swift
//  SwiftAgentUI
//
//  An agent's context at a glance: how full it is until its next
//  compaction, how big it is, what fills it, which
//  sections and entries cost the most, how much compaction folded away, and
//  whether the prompt's order lets a provider's cache do its job.
//

import SwiftAgent
import SwiftUI

/// A summary of what fills an agent's context and where its size goes.
public struct ContextOverview: View {
    private let context: AgentContext
    private let largestCount: Int
    private let contextUsage: ContextUsage?

    @Environment(\.contextMeasure) private var measure

    /// `largestCount` caps the lists of largest sections and entries. `contextUsage` is how full `context` is, left out
    /// when nil.
    public init(context: AgentContext, largestCount: Int = 8, contextUsage: ContextUsage? = nil) {
        self.context = context
        self.largestCount = largestCount
        self.contextUsage = contextUsage
    }

    public var body: some View {
        let breakdown = ContextBreakdown(context: context, measure: measure)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let contextUsage {
                    InspectorGroup(title: "Until the next compaction") {
                        ContextUsageGauge(contextUsage, style: .bar)
                    }
                }
                metrics(breakdown)
                InspectorGroup(title: "What the next request sends", trailing: measure.format(breakdown.total)) {
                    ContextBreakdownBar(breakdown)
                }
                cacheOrder
                HStack(alignment: .top, spacing: 16) {
                    largestSections(breakdown)
                    largestEntries
                }
                stability(breakdown)
            }
            .padding()
        }
    }

    // MARK: - Parts

    private func metrics(_ breakdown: ContextBreakdown) -> some View {
        let turns = ConversationTurn.turns(in: context.entries).count
        let active = context.entries.filter(\.isActive).count
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
            MetricTile(title: "Sent", value: measure.format(breakdown.total), detail: "prompt and active entries")
            MetricTile(title: "Prompt", value: measure.format(breakdown.promptSize),
                       detail: "\(breakdown.sections.count) sections")
            MetricTile(title: "Conversation", value: measure.format(breakdown.conversationSize),
                       detail: "\(active) entries in \(turns) turns")
            MetricTile(title: "Folded by compaction", value: measure.format(breakdown.summarizedSize),
                       detail: "\(breakdown.summarizedCount) entries kept, not sent",
                       color: breakdown.summarizedCount > 0 ? .brown : .secondary)
        }
    }

    @ViewBuilder
    private var cacheOrder: some View {
        let issues = CacheOrderIssue.issues(in: context.sections)
        if !issues.isEmpty {
            InspectorGroup(title: "Prompt cache order", trailing: "\(issues.count) to review") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(issues) { issue in
                        Label {
                            Text(LocalizedStringKey(Self.explanation(of: issue)))
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.yellow)
                        }
                        .font(.callout)
                    }
                }
            }
        }
    }

    private static func explanation(of issue: CacheOrderIssue) -> String {
        let volatile = issue.volatile.stability?.rawValue ?? ""
        let steadier = issue.steadier.stability?.rawValue ?? ""
        return "**\(issue.volatile.title ?? issue.volatile.id)** changes every \(volatile) but comes before "
            + "**\(issue.steadier.title ?? issue.steadier.id)** (\(steadier)), so each change also costs the "
            + "prompt cache everything from there on. Move it later."
    }

    private func largestSections(_ breakdown: ContextBreakdown) -> some View {
        let largest = breakdown.sections.sorted { $0.size > $1.size }.prefix(largestCount)
        let top = largest.first?.size ?? 1
        return InspectorGroup(title: "Largest sections") {
            if largest.isEmpty {
                Text("The prompt is empty.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(largest)) { item in
                    SizeRow(
                        label: item.section.title ?? item.section.id,
                        caption: item.section.kind.rawValue,
                        size: item.size,
                        fraction: Double(item.size) / Double(max(top, 1)),
                        color: ContextPalette.color(for: item.section.kind)
                    )
                }
            }
        }
    }

    private var largestEntries: some View {
        let sized = context.entries.filter(\.isActive).map { ($0, measure.size(of: $0.message)) }
        let largest = sized.sorted { $0.1 > $1.1 }.prefix(largestCount)
        let top = largest.first?.1 ?? 1
        return InspectorGroup(title: "Largest entries") {
            if largest.isEmpty {
                Text("No conversation yet.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(largest), id: \.0.id) { entry, size in
                    SizeRow(
                        label: entry.headline,
                        caption: entry.kind.label + (entry.round.map { " · round \($0)" } ?? ""),
                        size: size,
                        fraction: Double(size) / Double(max(top, 1)),
                        color: ContextPalette.color(for: entry.kind)
                    )
                }
            }
        }
    }

    private func stability(_ breakdown: ContextBreakdown) -> some View {
        let groups: [(String, [ContextBreakdown.SectionSize])] = [
            ("Fixed", breakdown.sections.filter { $0.section.stability == .fixed }),
            ("Session", breakdown.sections.filter { $0.section.stability == .session }),
            ("Turn", breakdown.sections.filter { $0.section.stability == .turn }),
            ("Round", breakdown.sections.filter { $0.section.stability == .round }),
            ("Undeclared", breakdown.sections.filter { $0.section.stability == nil })
        ]
        return InspectorGroup(title: "Prompt by stability") {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                ForEach(groups, id: \.0) { name, sections in
                    GridRow {
                        Text(name)
                        Text("\(sections.count) sections")
                            .foregroundStyle(.secondary)
                        Text(measure.format(sections.reduce(0) { $0 + $1.size }))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
        }
    }
}

/// A labelled bar showing one item's size relative to the largest.
private struct SizeRow: View {
    let label: String
    let caption: String
    let size: Int
    let fraction: Double
    let color: Color

    @Environment(\.contextMeasure) private var measure

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(measure.format(size))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            GeometryReader { proxy in
                Capsule()
                    .fill(color.opacity(0.7))
                    .frame(width: max(proxy.size.width * fraction, 2))
            }
            .frame(height: 4)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}

extension ContextEntry {
    /// A one-line description of the entry: its tool, or the start of what it says.
    var headline: String {
        if let section { return section.title ?? section.id }
        if let calls = message.tool_calls, !calls.isEmpty {
            return "Calls " + calls.map { AgentLoop.shortToolName($0.function.name) }.joined(separator: ", ")
        }
        if kind == .toolResult, let name = message.name {
            return "Result of " + AgentLoop.shortToolName(name)
        }
        return AgentLoop.summarize(message.content ?? "", limit: 60)
    }
}

// MARK: - Previews

#Preview("Overview") {
    ContextOverview(context: InspectorSamples.context, contextUsage: InspectorSamples.contextUsage)
        .frame(width: 760, height: 640)
}
