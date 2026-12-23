//
//  ContextUsageGauge.swift
//  SwiftAgentUI
//
//  How full an agent's context is until its next compaction, drawn the same
//  way in every agent view: a ring and a percentage, or a wide bar with the
//  figures behind it.
//

import SwiftAgent
import SwiftUI

/// How full a context is, as a percentage of the way to its next compaction.
public struct ContextUsageGauge: View {
    /// How much room the gauge takes.
    public enum Style: Sendable {
        /// A small ring and the percentage, for a row that is already about one agent.
        case percentage
        /// The ring and percentage with "context", for places that don't say what is being measured.
        case labelled
        /// A full-width bar with the percentage, what has been used and what sets off compaction.
        case bar
    }

    private let usage: ContextUsage
    private let style: Style

    public init(_ usage: ContextUsage, style: Style = .labelled) {
        self.usage = usage
        self.style = style
    }

    public var body: some View {
        content
            .help(usage.explanation)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Context until compaction")
            .accessibilityValue("\(usage.percentText) full")
    }

    // MARK: - Parts

    @ViewBuilder
    private var content: some View {
        switch style {
        case .percentage:
            compact(usage.percentText)
        case .labelled:
            compact("\(usage.percentText) context")
        case .bar:
            bar
        }
    }

    private func compact(_ text: String) -> some View {
        HStack(spacing: 4) {
            ring
            Text(text)
                .monospacedDigit()
                .foregroundStyle(usage.level == .comfortable ? Color.secondary : usage.level.color)
        }
        .font(.caption)
        .lineLimit(1)
        .fixedSize()
    }

    private var ring: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.25), lineWidth: 2)
            Circle()
                .trim(from: 0, to: usage.fraction)
                .stroke(usage.level.color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 10, height: 10)
    }

    private var bar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(usage.percentText) full")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(usage.level == .comfortable ? Color.primary : usage.level.color)
                Spacer()
                Text(usage.amount)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.15))
                    Capsule()
                        .fill(usage.level.color)
                        .frame(width: proxy.size.width * usage.fraction)
                }
            }
            .frame(height: 8)
        }
    }
}

// MARK: - Presentation

extension ContextUsage {
    /// How close compaction is, as a colour a person can read at a glance.
    enum Level {
        case comfortable
        case filling
        case nearlyFull

        var color: Color {
            switch self {
            case .comfortable: return .accentColor
            case .filling: return .orange
            case .nearlyFull: return .red
            }
        }
    }

    var level: Level {
        switch fraction {
        case ..<0.75: return .comfortable
        case ..<0.9: return .filling
        default: return .nearlyFull
        }
    }

    /// "42%", or "<1%" for a context that has only just started.
    var percentText: String {
        percent == 0 && used > 0 ? "<1%" : "\(percent)%"
    }

    /// What has been used of what sets off compaction: "105k of 250k tokens".
    var amount: String {
        switch unit {
        case .tokens:
            return "\(ContextMeasure.compact(used)) of \(ContextMeasure.compact(limit)) tokens"
        case .toolRounds:
            return "\(used) of \(limit) tool rounds"
        }
    }

    /// The percentage in words, for help text.
    var explanation: String {
        isFull
            ? "Context is full (\(amount)). It will be compacted as soon as it can be."
            : "Context is \(percentText) full: \(amount) until it is next compacted."
    }
}

// MARK: - Previews

#Preview("Context usage") {
    VStack(alignment: .leading, spacing: 16) {
        ForEach([1_000, 105_000, 200_000, 240_000, 260_000], id: \.self) { used in
            let usage = ContextUsage(used: used, limit: 250_000, unit: .tokens)
            HStack(spacing: 20) {
                ContextUsageGauge(usage, style: .percentage)
                ContextUsageGauge(usage)
            }
            ContextUsageGauge(usage, style: .bar)
        }
        ContextUsageGauge(ContextUsage(used: 13, limit: 31, unit: .toolRounds), style: .bar)
    }
    .padding()
    .frame(width: 420)
}
