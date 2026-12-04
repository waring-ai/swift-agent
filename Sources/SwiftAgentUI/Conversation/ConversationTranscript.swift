//
//  ConversationTranscript.swift
//  SwiftAgentUI
//
//  The whole conversation a context holds, turn by turn, including what
//  compaction folded away, which a model never sees again but the context
//  keeps. Filters narrow it to entry kinds or text.
//

import SwiftAgent
import SwiftUI

/// A context's conversation, grouped by turn, with filters for folded entries, kinds and text.
public struct ConversationTranscript: View {
    private let context: AgentContext

    @Environment(\.contextMeasure) private var measure
    @State private var showsFolded: Bool
    @State private var hiddenKinds: Set<ContextEntry.Kind> = []
    @State private var query = ""

    /// `showsFolded` starts the transcript showing entries compaction folded away.
    public init(context: AgentContext, showsFolded: Bool = true) {
        self.context = context
        _showsFolded = State(initialValue: showsFolded)
    }

    public var body: some View {
        VStack(spacing: 0) {
            filterBar
            Divider()
            if visibleEntries.isEmpty {
                InspectorEmptyState(
                    title: context.entries.isEmpty ? "No conversation yet" : "Nothing matches",
                    systemImage: "bubble.left.and.bubble.right"
                )
            } else {
                transcript
            }
        }
    }

    // MARK: - Parts

    private var filterBar: some View {
        HStack(spacing: 10) {
            TextField("Filter text", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 240)
            Toggle("Folded entries", isOn: $showsFolded)
            Menu {
                ForEach(Self.kinds, id: \.self) { kind in
                    Toggle(kind.label, isOn: Binding(
                        get: { !hiddenKinds.contains(kind) },
                        set: { isShown in
                            if isShown { hiddenKinds.remove(kind) } else { hiddenKinds.insert(kind) }
                        }
                    ))
                }
            } label: {
                Label(hiddenKinds.isEmpty ? "All kinds" : "\(Self.kinds.count - hiddenKinds.count) kinds",
                      systemImage: "line.3.horizontal.decrease.circle")
            }
            .fixedSize()
            Spacer()
            Text("\(visibleEntries.count) of \(context.entries.count) entries")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(8)
    }

    private var transcript: some View {
        let folded = foldedCounts
        let callNames = callNamesByID
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(ConversationTurn.turns(in: visibleEntries)) { turn in
                    turnHeader(turn)
                    ForEach(turn.entries) { entry in
                        ContextEntryRow(
                            entry: entry,
                            foldedCount: folded[entry.id] ?? 0,
                            callName: entry.message.tool_call_id.flatMap { callNames[$0] }
                        )
                        .padding(.leading, 8)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
    }

    private func turnHeader(_ turn: ConversationTurn) -> some View {
        let size = turn.entries.filter(\.isActive).reduce(0) { $0 + measure.size(of: $1.message) }
        return HStack {
            Text(turn.turnID == nil ? "Earlier history" : "Turn")
                .font(.subheadline.weight(.semibold))
            if let turnID = turn.turnID {
                Text(turnID.prefix(8))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .help(turnID)
            }
            if turn.rounds > 0 {
                Text("\(turn.rounds) rounds")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(turn.entries.count) entries · " + (turn.entries.contains(where: \.isActive) ? "\(measure.format(size)) sent" : "all folded"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 14)
        .padding(.bottom, 4)
        .overlay(alignment: .bottom) { Divider() }
    }

    // MARK: - Helpers

    private static let kinds: [ContextEntry.Kind] = [.user, .assistant, .toolResult, .summary, .update, .other]

    private var visibleEntries: [ContextEntry] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return context.entries.filter { entry in
            (showsFolded || entry.isActive)
                && !hiddenKinds.contains(entry.kind)
                && (needle.isEmpty || entry.matches(needle))
        }
    }

    /// How many entries each summary entry folded, by the summary's id.
    private var foldedCounts: [String: Int] {
        var counts: [String: Int] = [:]
        for entry in context.entries {
            if case .summarized(let summaryID?) = entry.state {
                counts[summaryID, default: 0] += 1
            }
        }
        return counts
    }

    /// The tool each call id called, for results whose message doesn't name it.
    private var callNamesByID: [String: String] {
        var names: [String: String] = [:]
        for call in context.entries.flatMap({ $0.message.tool_calls ?? [] }) {
            names[call.id] = call.function.name
        }
        return names
    }
}

extension ContextEntry {
    /// Whether the entry's text, tool names or arguments contain `needle`, ignoring case.
    func matches(_ needle: String) -> Bool {
        let haystacks = [message.content ?? "", message.name ?? "", section?.id ?? ""]
            + (message.tool_calls ?? []).flatMap { [$0.function.name, $0.function.arguments] }
        return haystacks.contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

// MARK: - Previews

#Preview("Transcript") {
    ConversationTranscript(context: InspectorSamples.context)
        .frame(width: 720, height: 640)
}
