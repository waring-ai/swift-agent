//
//  ChatDelegationRow.swift
//  SwiftAgentUI
//
//  A `delegate` call as its helpers: one line each saying what the helper is
//  doing or how it ended, opening into its tool calls and its report.
//

import SwiftAgent
import SwiftUI

/// A `delegate` call in an opened `ChatToolActivity`, with its helpers under it.
struct ChatDelegationRow: View {
    let step: ChatToolStep

    @Environment(\.chatToolTitle) private var customTitle

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                ChatToolStateIcon(state: step.state)
                Text(customTitle(step) ?? step.title)
                    .font(.callout.weight(.medium))
                if let duration = step.duration {
                    Text(duration)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
            ChatHelperList(helpers: step.helpers)
                .padding(.leading, 20)
        }
        .padding(.vertical, 2)
    }
}

/// The helpers of one `delegate` call, in the order of their tasks.
struct ChatHelperList: View {
    let helpers: [ChatHelper]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(helpers) { helper in
                ChatHelperRow(helper: helper)
            }
        }
    }
}

/// One helper: its task and what it is doing or did, opening into its tool calls and report.
struct ChatHelperRow: View {
    let helper: ChatHelper

    @Environment(\.chatToolTitle) private var customTitle
    @State private var showsDetail: Bool

    init(helper: ChatHelper, showsDetail: Bool = false) {
        self.helper = helper
        _showsDetail = State(initialValue: showsDetail)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                showsDetail.toggle()
            } label: {
                summary
            }
            .buttonStyle(.plain)
            if showsDetail {
                detail
                    .padding(.leading, 20)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Parts

    private var summary: some View {
        HStack(spacing: 6) {
            ChatToolStateIcon(state: helper.state)
            Text(helper.run.title)
                .font(.callout)
                .lineLimit(1)
                .layoutPriority(1)
            if helper.run.canEdit {
                Image(systemName: "pencil")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("May change things")
                    .accessibilityLabel("May change things")
            }
            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if helper.run.outcome == .cutShort {
                Text("Ran out of rounds")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
            if let duration = helper.run.duration {
                Text(duration)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(helper.steps) { step in
                ChatToolStepRow(step: step)
            }
            if let report = helper.run.report {
                VStack(alignment: .leading, spacing: 2) {
                    Text(helper.run.outcome == .failed ? "Error" : "Report")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ExpandableText(text: report, limit: 600, lineLimit: 8)
                }
            } else if helper.steps.isEmpty {
                Text("No tool calls yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Helpers

    /// What it is doing now, else how many tools it has used.
    private var status: String {
        if let step = helper.currentStep {
            let title = customTitle(step) ?? step.title
            return step.subject.map { "\(title) \($0)…" } ?? "\(title)…"
        }
        switch helper.toolCount {
        case 0: return helper.isRunning ? "Thinking…" : "No tools"
        case 1: return "1 tool"
        default: return "\(helper.toolCount) tools"
        }
    }
}

// MARK: - Previews

#Preview("Delegation") {
    VStack(alignment: .leading, spacing: 12) {
        ChatToolActivity(steps: [ChatDelegationSamples.running])
        ChatToolActivity(steps: [ChatDelegationSamples.finished], isExpanded: true)
        ChatHelperRow(helper: ChatDelegationSamples.running.helpers[0], showsDetail: true)
    }
    .padding()
    .frame(width: 520)
}

enum ChatDelegationSamples {
    static let running = ChatToolStep(id: "1", name: AgentDelegation.toolName, helpers: [
        ChatHelper(
            run: DelegatedRun(
                agent: AgentIdentity(id: "helper-1", name: "Helper 1"),
                title: "Audit form controls",
                outcome: .finished,
                toolCalls: 1,
                duration: "48.0s",
                report: "Two fields have no label: Search and Amount."
            ),
            steps: [
                ChatToolStep(
                    id: "a",
                    name: "files__read",
                    arguments: .object(["path": .string("Sources/Form.swift")]),
                    state: .succeeded,
                    result: "struct Form { … }",
                    duration: "0.2s"
                ),
            ]
        ),
        ChatHelper(
            run: DelegatedRun(
                agent: AgentIdentity(id: "helper-2", name: "Helper 2"),
                title: "Rebuild ActionSheet",
                canEdit: true
            ),
            steps: [
                ChatToolStep(
                    id: "b",
                    name: "update_design_system",
                    arguments: .object(["name": .string("ActionSheet")])
                ),
            ]
        ),
        ChatHelper(
            run: DelegatedRun(agent: AgentIdentity(id: "helper-3", name: "Helper 3"), title: "Check Flex patterns")
        ),
    ])

    static let finished = ChatToolStep(id: "2", name: AgentDelegation.toolName, state: .succeeded, duration: "61.2s", helpers: [
        ChatHelper(run: DelegatedRun(
            agent: AgentIdentity(id: "helper-1", name: "Helper 1"),
            title: "Audit form controls",
            outcome: .finished,
            toolCalls: 14,
            duration: "48.0s",
            report: "Two fields have no label."
        )),
        ChatHelper(run: DelegatedRun(
            agent: AgentIdentity(id: "helper-2", name: "Helper 2"),
            title: "Check Flex patterns",
            outcome: .cutShort,
            toolCalls: 40,
            duration: "61.2s",
            report: "Checked six of nine."
        )),
        ChatHelper(run: DelegatedRun(
            agent: AgentIdentity(id: "helper-3", name: "Helper 3"),
            title: "Rebuild ActionSheet",
            canEdit: true,
            outcome: .failed,
            toolCalls: 3,
            duration: "9.4s",
            report: "The endpoint is overloaded."
        )),
    ])
}
