//
//  ContextEntryRow.swift
//  SwiftAgentUI
//
//  One conversation entry as the transcript shows it: who said it, in which
//  round, what it costs, what it says, the tool calls it makes or answers,
//  its attachments, and whether compaction folded it away.
//

import SwiftAgent
import SwiftUI

/// A conversation entry with its kind, round, size, content, tool calls and attachments.
public struct ContextEntryRow: View {
    private let entry: ContextEntry
    private let foldedCount: Int
    private let callName: String?

    @Environment(\.contextMeasure) private var measure

    /// `foldedCount` is how many entries a summary entry stands for; `callName` names the call a tool
    /// result answers, when the result's message doesn't.
    public init(entry: ContextEntry, foldedCount: Int = 0, callName: String? = nil) {
        self.entry = entry
        self.foldedCount = foldedCount
        self.callName = callName
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(ContextPalette.color(for: entry.kind))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 6) {
                header
                if let section = entry.section {
                    Text("Update: \(section.title ?? section.id)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let content = entry.message.content, !content.isEmpty {
                    ExpandableText(text: content, isMonospaced: entry.kind == .toolResult)
                }
                ForEach(entry.message.tool_calls ?? [], id: \.id) { call in
                    ToolCallView(call: call)
                }
                if !entry.message.attachments.isEmpty {
                    AttachmentList(attachments: entry.message.attachments)
                }
            }
        }
        .padding(.vertical, 6)
        .opacity(entry.isActive ? 1 : 0.55)
    }

    // MARK: - Parts

    private var header: some View {
        HStack(spacing: 6) {
            InspectorBadge(text: entry.kind.label, color: ContextPalette.color(for: entry.kind))
            if entry.kind == .toolResult, let name = entry.message.name ?? callName {
                Text(AgentLoop.shortToolName(name))
                    .font(.caption.monospaced())
            }
            if let round = entry.round {
                Text("round \(round)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if case .summarized(let summaryID) = entry.state {
                InspectorBadge(
                    text: summaryID == nil ? "Dropped" : "Folded into summary",
                    color: .brown,
                    systemImage: "rectangle.compress.vertical"
                )
            }
            if foldedCount > 0 {
                InspectorBadge(text: "Stands for \(foldedCount) entries", color: .brown)
            }
            Spacer(minLength: 4)
            Text(measure.format(measure.size(of: entry.message)))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .help(entry.id)
    }
}

/// A tool call the model made, with its arguments pretty-printed on demand.
struct ToolCallView: View {
    let call: ToolCall

    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Text(arguments)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "wrench.and.screwdriver")
                    .foregroundStyle(.secondary)
                Text(AgentLoop.shortToolName(call.function.name))
                    .font(.callout.monospaced().weight(.medium))
                Text(AgentLoop.summarize(call.function.arguments, limit: 80))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var arguments: String {
        JSONValue.parse(call.function.arguments)?.prettyText() ?? call.function.arguments
    }
}

/// A message's images and files, by name or type and where their bytes are.
struct AttachmentList: View {
    let attachments: [ChatAttachment]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
                InspectorBadge(text: label(for: attachment), color: .secondary, systemImage: icon(for: attachment))
            }
        }
    }

    private func label(for attachment: ChatAttachment) -> String {
        let name = attachment.name ?? attachment.mimeType ?? "attachment"
        switch attachment.source {
        case .url(let url): return "\(name) · \(url.host ?? url.lastPathComponent)"
        case .data(let data): return "\(name) · \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))"
        case .reference(let id): return "\(name) · ref \(id)"
        }
    }

    private func icon(for attachment: ChatAttachment) -> String {
        (attachment.mimeType ?? "").hasPrefix("image/") ? "photo" : "doc"
    }
}

// MARK: - Previews

#Preview("Entries") {
    VStack(alignment: .leading) {
        ForEach(InspectorSamples.context.entries.suffix(4)) { entry in
            ContextEntryRow(entry: entry)
        }
    }
    .padding()
    .frame(width: 560)
}
