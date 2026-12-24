//
//  ChatToolActivity.swift
//  SwiftAgentUI
//
//  The tools an agent used between two messages, shown as one quiet line
//  that opens into each call, its input and what came back. While a call
//  runs, the line says what the agent is doing.
//

import SwiftAgent
import SwiftUI

/// A run of tool calls, collapsed to one line until opened.
public struct ChatToolActivity: View {
    private let steps: [ChatToolStep]

    @Environment(\.chatToolTitle) private var customTitle
    @State private var isExpanded: Bool

    public init(steps: [ChatToolStep], isExpanded: Bool = false) {
        self.steps = steps
        _isExpanded = State(initialValue: isExpanded)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    isExpanded.toggle()
                }
            } label: {
                summary
            }
            .buttonStyle(.plain)
            if isExpanded {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(steps) { step in
                        if step.helpers.isEmpty {
                            ChatToolStepRow(step: step)
                        } else {
                            ChatDelegationRow(step: step)
                        }
                    }
                }
                .padding(.top, 6)
            } else if let running, !running.helpers.isEmpty {
                // Helpers can work for minutes, so what they are doing shows without opening the activity.
                ChatHelperList(helpers: running.helpers)
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Parts

    private var summary: some View {
        HStack(spacing: 8) {
            if running != nil {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 14, height: 14)
            } else {
                Image(systemName: "wrench.and.screwdriver")
                    .foregroundStyle(.secondary)
            }
            Text(headline)
                .font(.callout)
                .lineLimit(1)
            if failures > 0 {
                Text(failures == 1 ? "1 failed" : "\(failures) failed")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
        }
        .contentShape(Rectangle())
    }

    // MARK: - Helpers

    private var running: ChatToolStep? { steps.last { $0.state == .running } }

    /// The calls that failed, counting a delegation as its helpers.
    private var failures: Int {
        steps.map { step in
            step.helpers.isEmpty ? (step.state == .failed ? 1 : 0) : step.helpers.filter { $0.state == .failed }.count
        }.reduce(0, +)
    }

    private var headline: String {
        if let running {
            if !running.helpers.isEmpty {
                let done = running.helpers.filter { !$0.isRunning }.count
                return "\(customTitle(running) ?? running.title) · \(done) done"
            }
            let title = customTitle(running) ?? running.title
            return running.subject.map { "\(title) \(($0 as NSString).lastPathComponent)…" } ?? "\(title)…"
        }
        var seen: Set<String> = []
        let titles = steps.map { customTitle($0) ?? $0.title }.filter { seen.insert($0).inserted }
        let count = steps.count == 1 ? "Used 1 tool" : "Used \(steps.count) tools"
        return "\(count) · \(titles.joined(separator: ", "))"
    }
}

/// One call in an opened `ChatToolActivity`: its state, title and subject, opening into its input and output.
struct ChatToolStepRow: View {
    let step: ChatToolStep

    @Environment(\.chatToolTitle) private var customTitle
    @State private var showsDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                showsDetail.toggle()
            } label: {
                HStack(spacing: 6) {
                    ChatToolStateIcon(state: step.state)
                    Text(customTitle(step) ?? step.title)
                        .font(.callout.weight(.medium))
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
                    if let duration = step.duration {
                        Text(duration)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showsDetail {
                detail
                    .padding(.leading, 20)
            }
        }
        .padding(.vertical, 2)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let script = step.script {
                labelled("Script", ExpandableText(text: script, limit: 1200, lineLimit: 16, isMonospaced: true))
            }
            if let input = inputShown, input.objectValue?.isEmpty != true {
                labelled("Input", Text(input.prettyText())
                    .font(.caption.monospaced())
                    .textSelection(.enabled))
            }
            if let result = step.result, !result.isEmpty || step.attachments.isEmpty {
                labelled(step.state == .failed ? "Error" : "Output",
                         ExpandableText(text: result, limit: 600, lineLimit: 8, isMonospaced: true))
            }
            if !step.attachments.isEmpty {
                labelled("Attachments", ScrollView(.horizontal, showsIndicators: false) {
                    ChatAttachmentStrip(attachments: step.attachments)
                })
            }
        }
        .padding(8)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    /// The arguments to show as JSON: all of them, or for a script the ones beside its code.
    private var inputShown: JSONValue? {
        guard step.script != nil else {
            return step.arguments
        }
        var fields = step.arguments.objectValue ?? [:]
        fields["code"] = nil
        return fields.isEmpty ? nil : .object(fields)
    }

    private func labelled(_ title: String, _ content: some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
    }
}

/// A spinner while a call runs, then a tick or a warning.
struct ChatToolStateIcon: View {
    let state: ChatToolStep.State

    var body: some View {
        Group {
            switch state {
            case .running:
                ProgressView()
                    .controlSize(.small)
            case .succeeded:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
        .frame(width: 14, height: 14)
    }
}

// MARK: - Titles

private struct ChatToolTitleKey: EnvironmentKey {
    static let defaultValue: @Sendable (ChatToolStep) -> String? = { _ in nil }
}

extension EnvironmentValues {
    var chatToolTitle: @Sendable (ChatToolStep) -> String? {
        get { self[ChatToolTitleKey.self] }
        set { self[ChatToolTitleKey.self] = newValue }
    }
}

extension View {
    /// Names tool calls in chat views with `title`, such as "Search the web" for a `web__search` call. Return nil
    /// to keep a step's default, its tool name as words (`ChatToolStep.title`).
    public func chatToolTitles(_ title: @escaping @Sendable (ChatToolStep) -> String?) -> some View {
        environment(\.chatToolTitle, title)
    }
}

// MARK: - Previews

#Preview("Tool activity") {
    VStack(alignment: .leading, spacing: 12) {
        ChatToolActivity(steps: [
            ChatToolStep(id: "1", name: "files__read", arguments: .object(["path": .string("Sources/Tokenizer.swift")]),
                         state: .succeeded, result: "struct Tokenizer { … }", duration: "0.2s"),
            ChatToolStep(id: "2", name: "files__read", arguments: .object(["path": .string("Sources/Lexer.swift")]),
                         state: .failed, result: "ERROR: No such file", duration: "0.1s")
        ], isExpanded: true)
        ChatToolActivity(steps: [
            ChatToolStep(id: "3", name: "shell__test", arguments: .object(["filter": .string("TokenizerTests")]))
        ])
        ChatToolActivity(steps: [
            ChatToolStep(
                id: "4",
                name: "run_ocaml",
                arguments: .object(["code": .string("open Yojson.Safe.Util\nlet issues = Github.search_issues ~query:\"crash\" ()")]),
                state: .succeeded,
                result: "run r-3fa2c1 · ok · 0.42 s · 1 tool call",
                duration: "0.4s"
            )
        ], isExpanded: true)
    }
    .padding()
    .frame(width: 520)
}
