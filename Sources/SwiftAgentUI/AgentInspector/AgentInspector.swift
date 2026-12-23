//
//  AgentInspector.swift
//  SwiftAgentUI
//
//  The whole inspector: an agent's context, and the requests it made, in
//  every form the package has, switched with one picker. Hosts that want a
//  single form embed that view on its own instead.
//

import SwiftAgent
import SwiftUI

/// An agent's context and requests, as an overview, its prompt sections, its conversation, its requests
/// and raw JSON.
public struct AgentInspector: View {
    private let context: AgentContext
    private let exchanges: [RecordedExchange]
    private let contextUsage: ContextUsage?
    private let tabs: [AgentInspectorTab]

    @Environment(\.contextMeasure) private var hostMeasure
    @State private var selection: AgentInspectorTab
    @State private var chosenMeasure: ContextMeasure?

    /// `tabs` chooses which forms to offer, in order. The requests tab is left out when there are no
    /// `exchanges`. `contextUsage` is how full `context` is, such as `compaction.contextUsage(of: context)`; without
    /// it, the latest turn request in `exchanges` says how full it was then.
    public init(
        context: AgentContext,
        exchanges: [RecordedExchange] = [],
        tabs: [AgentInspectorTab] = AgentInspectorTab.allCases,
        initialTab: AgentInspectorTab = .overview,
        contextUsage: ContextUsage? = nil
    ) {
        self.context = context
        self.exchanges = exchanges
        self.contextUsage = contextUsage
            ?? exchanges.last { $0.metadata?.conversation != nil && $0.metadata?.purpose == .turn }?.metadata?.contextUsage
        let offered = tabs.filter { $0 != .requests || !exchanges.isEmpty }
        self.tabs = offered.isEmpty ? [.overview] : offered
        _selection = State(initialValue: offered.contains(initialTab) ? initialTab : (offered.first ?? .overview))
    }

    public var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .contextMeasure(measure)
    }

    // MARK: - Parts

    private var toolbar: some View {
        HStack(spacing: 12) {
            if tabs.count > 1 {
                Picker("View", selection: $selection) {
                    ForEach(tabs) { tab in
                        Label(tab.title, systemImage: tab.systemImage).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Spacer()
            if let contextUsage {
                ContextUsageGauge(contextUsage)
            }
            Picker("Measure", selection: measureBinding) {
                ForEach(measures, id: \.self) { measure in
                    Text(measure.unitName.capitalized).tag(measure)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .help(measure.isEstimate ? "Tokens are estimated from UTF-8 bytes." : "")
        }
        .padding(8)
    }

    @ViewBuilder
    private var content: some View {
        switch selection {
        case .overview:
            ContextOverview(context: context, contextUsage: contextUsage)
        case .prompt:
            PromptSectionsView(context: context)
        case .conversation:
            ConversationTranscript(context: context)
        case .requests:
            RequestsView(exchanges: exchanges)
        case .json:
            InspectorJSONView(context)
        }
    }

    // MARK: - Helpers

    private var measure: ContextMeasure { chosenMeasure ?? hostMeasure }

    /// The host's token estimate, when it set one, else the default; then bytes and characters.
    private var measures: [ContextMeasure] {
        [hostMeasure.isEstimate ? hostMeasure : .tokens, .utf8Bytes, .characters]
    }

    private var measureBinding: Binding<ContextMeasure> {
        Binding(get: { measure }, set: { chosenMeasure = $0 })
    }
}

// MARK: - Previews

#Preview("Inspector") {
    AgentInspector(
        context: InspectorSamples.context,
        exchanges: InspectorSamples.exchanges,
        contextUsage: InspectorSamples.contextUsage
    )
        .frame(width: 1_000, height: 720)
}
