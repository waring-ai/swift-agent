//
//  RequestsView.swift
//  SwiftAgentUI
//
//  The requests an agent made, newest first, beside the selected one in
//  full. Turn rounds and compaction calls are told apart, and failures and
//  requests still waiting stand out.
//

import SwiftAgent
import SwiftUI

/// Recorded requests listed newest first, with the selected one shown in a `RequestInspector`.
public struct RequestsView: View {
    private let exchanges: [RecordedExchange]

    @State private var selectedID: UUID?

    public init(exchanges: [RecordedExchange]) {
        self.exchanges = exchanges
    }

    public var body: some View {
        if exchanges.isEmpty {
            InspectorEmptyState(
                title: "No requests recorded",
                systemImage: "arrow.up.arrow.down",
                message: "Pass AgentInspectorStore.recording(_:) to the agent loop as its LLM client to record them."
            )
        } else {
            InspectorSplit(sidebarWidth: 280) {
                ForEach(exchanges.reversed()) { exchange in
                    SidebarRow(isSelected: exchange.id == selected?.id) {
                        selectedID = exchange.id
                    } content: {
                        ExchangeRow(exchange: exchange)
                    }
                }
            } detail: {
                if let selected {
                    RequestInspector(exchange: selected)
                        .id(selected.id)
                }
            }
        }
    }

    /// The selected request, or the newest when nothing is selected or the selection was dropped.
    private var selected: RecordedExchange? {
        exchanges.first { $0.id == selectedID } ?? exchanges.last
    }
}

/// A request as the list shows it: status, title, model, time and tokens.
private struct ExchangeRow: View {
    let exchange: RecordedExchange

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            status
            VStack(alignment: .leading, spacing: 2) {
                Text(exchange.title)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(exchange.startedAt, style: .time)
                    Text("·")
                    Text(exchange.request.model)
                        .lineLimit(1)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if let tokens = exchange.response?.usage?.prompt_tokens {
                Text(ContextMeasure.compact(tokens))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help("Prompt tokens the provider reported")
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch exchange.outcome {
        case .pending:
            ProgressView()
                .controlSize(.mini)
        case .failed:
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(.red)
        case .completed:
            Image(systemName: exchange.metadata?.purpose == .compaction ? "rectangle.compress.vertical" : "checkmark.circle")
                .foregroundStyle(exchange.metadata?.purpose == .compaction ? .brown : .green)
        }
    }
}

// MARK: - Previews

#Preview("Requests") {
    RequestsView(exchanges: InspectorSamples.exchanges)
        .frame(width: 980, height: 700)
}
