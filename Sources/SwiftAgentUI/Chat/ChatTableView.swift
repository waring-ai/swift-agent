//
//  ChatTableView.swift
//  SwiftAgentUI
//

import SwiftUI

/// A table that keeps short replies compact and scrolls wide columns inside the bubble.
struct ChatTableView: View {
    let table: ChatMarkdownTable

    @ScaledMetric private var columnWidth: CGFloat = 320

    var body: some View {
        ViewThatFits(in: .horizontal) {
            grid(maxWidth: columnWidth).fixedSize()
            grid(maxWidth: columnWidth / 2).fixedSize()
            ScrollView(.horizontal) {
                grid(maxWidth: columnWidth)
            }
        }
    }

    private func grid(maxWidth: CGFloat) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(table.header.indices, id: \.self) { column in
                    cell(table.header[column], column: column, maxWidth: maxWidth)
                        .gridColumnAlignment(table.alignments[column].horizontal)
                }
            }
            .fontWeight(.semibold)
            .accessibilityAddTraits(.isHeader)

            ForEach(table.rows.indices, id: \.self) { row in
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    ForEach(table.header.indices, id: \.self) { column in
                        cell(table.rows[row][column], column: column, maxWidth: maxWidth)
                    }
                }
            }
        }
        .textSelection(.enabled)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.secondary.opacity(0.2)))
    }

    private func cell(_ text: String, column: Int, maxWidth: CGFloat) -> some View {
        TableCellLayout(maxWidth: maxWidth) {
            Text(ChatMarkdown.inline(text))
                .multilineTextAlignment(table.alignments[column].text)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

// MARK: - Cell sizing

/// Give the grid the wrapped height even when it asks for the cell's ideal size.
private struct TableCellLayout: Layout {
    let maxWidth: CGFloat

    private var cellSize: ProposedViewSize {
        ProposedViewSize(width: maxWidth, height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(cellSize) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: cellSize)
    }
}

// MARK: - Alignment

private extension ChatMarkdownTable.Alignment {
    var horizontal: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var text: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

// MARK: - Previews

#Preview("Service usage") {
    ChatMessageBubble(text: """
        Current RAM usage for **Local**:

        | Service / guest | RAM used |
        |---|---:|
        | Neo4j | 786.5 MiB |
        | Tailscale (`waring-tailscale-local`) | 582.2 MiB |
        | Redis | 50.5 MiB |

        Stopped guests have no current reading.
        """, role: .assistant)
        .padding()
        .frame(width: 540)
}
