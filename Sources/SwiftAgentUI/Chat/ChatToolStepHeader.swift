//
//  ChatToolStepHeader.swift
//  SwiftAgentUI
//

import SwiftUI

/// The selectable part of a tool call. A delegation shows helpers in place of inline details.
struct ChatToolStepHeader: View {
    let step: ChatToolStep
    var showsDetail: Binding<Bool>?

    @Environment(\.chatToolTitle) private var customTitle
    @Environment(\.chatToolSelection) private var selection
    @Environment(\.chatToolContextSizes) private var showsSize
    @Environment(\.contextMeasure) private var measure

    var body: some View {
        if let selection {
            HStack(spacing: 4) {
                if let showsDetail {
                    disclosure(showsDetail)
                }
                Button {
                    selection.wrappedValue = step.id
                } label: {
                    label
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                }
                .accessibilityAddTraits(selection.wrappedValue == step.id ? .isSelected : [])
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            .background(
                Color.accentColor.opacity(selection.wrappedValue == step.id ? 0.15 : 0),
                in: RoundedRectangle(cornerRadius: 5)
            )
        } else if let showsDetail {
            Button {
                showsDetail.wrappedValue.toggle()
            } label: {
                label
            }
            .buttonStyle(.plain)
        } else {
            label
        }
    }

    private func disclosure(_ expanded: Binding<Bool>) -> some View {
        Button {
            expanded.wrappedValue.toggle()
        } label: {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                .frame(width: 20, height: 22)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(expanded.wrappedValue ? "Hide tool details" : "Show tool details")
    }

    @ViewBuilder
    private var label: some View {
        if showsSize {
            let size = Text(measure.format(step.contextSize(in: measure)))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    summary
                    size
                }
                VStack(alignment: .leading, spacing: 2) {
                    summary
                    size.padding(.leading, 20)
                }
            }
            .contentShape(Rectangle())
        } else {
            summary
        }
    }

    private var summary: some View {
        HStack(spacing: 6) {
            ChatToolStateIcon(state: step.state)
            Text(customTitle(step) ?? step.title)
                .font(.callout.weight(.medium))
                .lineLimit(showsSize ? 1 : nil)
                .layoutPriority(showsSize ? 1 : 0)
            if step.helpers.isEmpty {
                subject
            }
            if let duration = step.duration {
                Text(duration)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var subject: some View {
        if !step.attachments.isEmpty {
            Image(systemName: "photo")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(step.attachments.count == 1 ? "Returned an attachment" : "Returned attachments")
        }
        if let subject = step.subject {
            Text(subject)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

#Preview("Selectable tool") {
    ChatToolActivity(steps: [
        ChatToolStep(id: "read", name: "files__read", state: .succeeded, result: "Hello", duration: "0.2s"),
        ChatToolStep(id: "search", name: "files__search")
    ], isExpanded: true)
    .chatToolSelection(.constant("read"))
    .chatToolContextSizes()
    .padding()
    .frame(width: 380)
}
