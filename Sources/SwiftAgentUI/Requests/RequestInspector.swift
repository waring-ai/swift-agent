//
//  RequestInspector.swift
//  SwiftAgentUI
//
//  One request as it was sent: who sent it and why, what filled it, each
//  message with the conversation entry it stands for (and the original,
//  where compaction sent it rewritten), the tools it offered, and what came
//  back.
//

import SwiftAgent
import SwiftUI

/// A recorded request in full: attribution, breakdown, messages, tools and outcome.
public struct RequestInspector: View {
    private let exchange: RecordedExchange

    @Environment(\.contextMeasure) private var measure

    public init(exchange: RecordedExchange) {
        self.exchange = exchange
    }

    /// A request that was never recorded, such as one `AgentLoop.prepareRequest` built for a preview.
    public init(request: ChatCompletionRequest) {
        self.exchange = RecordedExchange(request: request)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                InspectorGroup(title: "What it sent", trailing: measure.format(breakdown.total)) {
                    ContextBreakdownBar(breakdown)
                }
                outcome
                messages
                tools
                InspectorGroup(title: "Wire JSON") {
                    DisclosureGroup("Request body as sent over HTTP") {
                        InspectorJSONView(request)
                            .frame(minHeight: 240, maxHeight: 480)
                    }
                }
            }
            .padding()
        }
    }

    // MARK: - Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(exchange.title)
                .font(.title3.weight(.semibold))
            HStack(spacing: 6) {
                InspectorBadge(text: request.model, color: .secondary, systemImage: "cpu")
                if let purpose = exchange.metadata?.purpose {
                    InspectorBadge(text: purpose.rawValue, color: purpose == .compaction ? .brown : .blue)
                }
                if let agent = exchange.metadata?.agent {
                    InspectorBadge(text: agent.name, color: .purple, systemImage: "person.crop.circle")
                        .help(agent.id + (agent.parentID.map { " · spawned by \($0)" } ?? ""))
                }
                if let usage = exchange.metadata?.contextUsage {
                    ContextUsageGauge(usage)
                }
                if let turnID = exchange.metadata?.turnID {
                    Text("turn \(turnID.prefix(8))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .help(turnID)
                }
                Text(exchange.startedAt, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let duration = exchange.duration {
                    Text(String(format: "%.1fs", duration))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var outcome: some View {
        switch exchange.outcome {
        case .pending:
            InspectorGroup(title: "Response") {
                ProgressView("Waiting for the model…")
                    .controlSize(.small)
            }
        case .failed(let reason):
            InspectorGroup(title: "Failed") {
                Label(reason, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        case .completed(let response):
            InspectorGroup(title: "Response", trailing: usageText(response.usage)) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(response.choices.enumerated()), id: \.offset) { _, choice in
                        if let content = choice.message.content, !content.isEmpty {
                            ExpandableText(text: content)
                        }
                        ForEach(choice.message.tool_calls ?? [], id: \.id) { call in
                            ToolCallView(call: call)
                        }
                        if let reason = choice.finish_reason {
                            Text("Finished: \(reason)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var messages: some View {
        let entries = entriesByMessage
        let segments = manifest.segments
        return InspectorGroup(title: "Messages", trailing: "\(request.messages.count)") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(request.messages.enumerated()), id: \.offset) { index, message in
                    RequestMessageRow(
                        index: index,
                        message: message,
                        slot: entries[index],
                        segments: segments.filter { $0.message == index }
                    )
                    if index < request.messages.count - 1 {
                        Divider()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var tools: some View {
        if let tools = request.tools, !tools.isEmpty {
            InspectorGroup(title: "Tools offered", trailing: "\(tools.count) · \(measure.format(breakdown.size(of: .tools)))") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(tools, id: \.function.name) { tool in
                        DisclosureGroup {
                            Text(tool.function.parameters.prettyText(keyOrder: ["type", "properties", "required"]))
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            HStack {
                                Text(AgentLoop.shortToolName(tool.function.name))
                                    .font(.callout.monospaced().weight(.medium))
                                    .help(tool.function.name)
                                Text(tool.function.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Text(measure.format(measure.size(of: tool)))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private var request: ChatCompletionRequest { exchange.request }

    private var breakdown: ContextBreakdown { ContextBreakdown(request: request, measure: measure) }

    private var manifest: ContextManifest {
        exchange.metadata?.context?.validated(against: request.messages) ?? ContextManifest()
    }

    /// Each message's entry and how it was sent, by message index, as the request's window says.
    private var entriesByMessage: [Int: RequestMessageRow.Slot] {
        guard let conversation = exchange.metadata?.conversation, let window = exchange.metadata?.window else {
            return [:]
        }
        var byID: [String: ContextEntry] = [:]
        for entry in conversation.entries where byID[entry.id] == nil {
            byID[entry.id] = entry
        }
        var result: [Int: RequestMessageRow.Slot] = [:]
        for slot in window.slots {
            guard let entry = byID[slot.entryID] else { continue }
            result[slot.message] = RequestMessageRow.Slot(entry: entry, isMasked: slot.isMasked)
        }
        return result
    }

    private func usageText(_ usage: Usage?) -> String? {
        guard let usage else { return nil }
        var parts: [String] = []
        if let prompt = usage.prompt_tokens {
            let cached = usage.cachedPromptTokens.map { " (\(ContextMeasure.compact($0)) cached)" } ?? ""
            parts.append("\(ContextMeasure.compact(prompt)) in\(cached)")
        }
        if let completion = usage.completion_tokens {
            parts.append("\(ContextMeasure.compact(completion)) out")
        }
        if let cost = usage.cost {
            parts.append(String(format: "$%.4f", cost))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// One message of a request, with the entry it stands for and the sections it holds.
struct RequestMessageRow: View {
    struct Slot {
        var entry: ContextEntry
        var isMasked: Bool
    }

    let index: Int
    let message: ChatMessage
    let slot: Slot?
    let segments: [ContextSegment]

    @Environment(\.contextMeasure) private var measure
    @State private var showsOriginal = false
    @State private var showsWholePrompt = false

    /// How many lines of a system prompt show before "Show all".
    private static let promptLines = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("#\(index)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                InspectorBadge(text: message.role, color: color)
                if let slot {
                    Text("entry \(slot.entry.id.prefix(8))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .help(slot.entry.id)
                    if slot.isMasked {
                        InspectorBadge(text: "Sent rewritten", color: .orange, systemImage: "eye.slash")
                    }
                }
                if !segments.isEmpty {
                    Text("\(segments.count) sections")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(measure.format(measure.size(of: message)))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            content
            if let slot, slot.isMasked {
                DisclosureGroup("Original entry", isExpanded: $showsOriginal) {
                    ExpandableText(text: slot.entry.message.content ?? "", isMonospaced: true)
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var content: some View {
        let text = message.content ?? ""
        if !segments.isEmpty {
            HighlightedText(text: text, highlights: segments.map {
                TextHighlight(start: $0.start, length: $0.length,
                              color: ContextPalette.color(for: $0.section.kind), label: $0.section.id)
            })
            .lineLimit(showsWholePrompt ? nil : Self.promptLines)
            if text.reduce(0, { $1 == "\n" ? $0 + 1 : $0 }) >= Self.promptLines {
                Button(showsWholePrompt ? "Show less" : "Show all") {
                    showsWholePrompt.toggle()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            DisclosureGroup("Sections") {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                        HStack(spacing: 6) {
                            ColorDot(color: ContextPalette.color(for: segment.section.kind))
                            Text(segment.section.title ?? segment.section.id)
                            Spacer()
                            Text(measure.format(measure.size(of: segment.section.text)))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                }
            }
            .font(.caption)
        } else if !text.isEmpty {
            ExpandableText(text: text, limit: 800, isMonospaced: message.role == "tool")
        }
        ForEach(message.tool_calls ?? [], id: \.id) { call in
            ToolCallView(call: call)
        }
        if !message.attachments.isEmpty {
            AttachmentList(attachments: message.attachments)
        }
    }

    private var color: Color {
        if let slot { return ContextPalette.color(for: slot.entry.kind) }
        return message.role == "system" ? .blue : ContextPalette.color(for: ContextEntry.Kind(role: message.role))
    }
}

// MARK: - Previews

#Preview("Request") {
    RequestInspector(exchange: InspectorSamples.exchanges[1])
        .frame(width: 720, height: 800)
}
