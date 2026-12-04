//
//  ContextBreakdownBar.swift
//  SwiftAgentUI
//
//  A breakdown as one proportional bar with a legend: what fills a context
//  at a glance, and how much of it each kind takes.
//

import SwiftAgent
import SwiftUI

/// A stacked bar of a breakdown's slices, with a legend giving each slice's size and share.
public struct ContextBreakdownBar: View {
    private let breakdown: ContextBreakdown
    private let showsLegend: Bool

    public init(_ breakdown: ContextBreakdown, showsLegend: Bool = true) {
        self.breakdown = breakdown
        self.showsLegend = showsLegend
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            bar
            if showsLegend {
                legend
            }
        }
    }

    // MARK: - Parts

    private var visibleSlices: [ContextBreakdown.Slice] {
        breakdown.slices.filter { $0.size > 0 }
    }

    private var bar: some View {
        GeometryReader { proxy in
            let total = max(breakdown.total, 1)
            let gaps = CGFloat(max(visibleSlices.count - 1, 0))
            let width = max(proxy.size.width - gaps, 0)
            HStack(spacing: 1) {
                ForEach(visibleSlices) { slice in
                    Rectangle()
                        .fill(ContextPalette.color(for: slice.category))
                        .frame(width: max(width * CGFloat(slice.size) / CGFloat(total), 1))
                        .help("\(slice.category.label): \(breakdown.measure.format(slice.size))")
                }
            }
        }
        .frame(height: 14)
        .background(Color.secondary.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var legend: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(visibleSlices) { slice in
                HStack(spacing: 6) {
                    ColorDot(color: ContextPalette.color(for: slice.category))
                    Text(slice.category.label)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(breakdown.measure.format(slice.size))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(percentage(of: slice))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .frame(width: 38, alignment: .trailing)
                }
                .font(.caption)
            }
        }
    }

    // MARK: - Helpers

    private func percentage(of slice: ContextBreakdown.Slice) -> String {
        guard breakdown.total > 0 else { return "–" }
        let share = Double(slice.size) / Double(breakdown.total) * 100
        return share < 1 ? "<1%" : String(format: "%.0f%%", share)
    }

    private var accessibilitySummary: String {
        visibleSlices.map { "\($0.category.label) \(percentage(of: $0))" }.joined(separator: ", ")
    }
}
