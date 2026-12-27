//
//  ChatMessageBubble.swift
//  SwiftAgentUI
//
//  A message as a chat shows it: the person's in a tinted bubble on the
//  trailing side, the agent's on the leading side with its Markdown rendered.
//

import SwiftAgent
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One message in a chat, with any images and files it carries.
public struct ChatMessageBubble: View {
    /// Who said the message.
    public enum Role: Sendable, Equatable {
        case user
        case assistant
    }

    private let text: String
    private let role: Role
    private let attachments: [ChatAttachment]

    public init(text: String, role: Role, attachments: [ChatAttachment] = []) {
        self.text = text
        self.role = role
        self.attachments = attachments
    }

    public var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            if role == .user {
                Spacer(minLength: 60)
            }
            VStack(alignment: role == .user ? .trailing : .leading, spacing: 6) {
                if !attachments.isEmpty {
                    ChatAttachmentStrip(attachments: attachments)
                }
                if !text.isEmpty {
                    bubble
                }
            }
            .frame(maxWidth: 640, alignment: role == .user ? .trailing : .leading)
            if role == .assistant {
                Spacer(minLength: 60)
            }
        }
    }

    // MARK: - Parts

    @ViewBuilder
    private var bubble: some View {
        switch role {
        case .user:
            Text(ChatMarkdown.attributed(text))
                .textSelection(.enabled)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(ChatMarkdown.blocks(in: text).enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .prose(let prose):
                        Text(ChatMarkdown.attributed(prose))
                            .textSelection(.enabled)
                    case .table(let table):
                        ChatTableView(table: table)
                    case .code(let code, let language):
                        ChatCodeBlock(code: code, language: language)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

/// A fenced code block from an agent's message, with its language and a copy button.
struct ChatCodeBlock: View {
    let code: String
    let language: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "code")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                ChatCopyButton(text: code)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            Divider()
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
            }
        }
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.secondary.opacity(0.2)))
    }
}

/// Copies text to the pasteboard, and says so.
struct ChatCopyButton: View {
    let text: String

    @State private var didCopy = false

    var body: some View {
        Button {
            copy()
            didCopy = true
        } label: {
            Label(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .font(.caption2)
    }

    private func copy() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

// MARK: - Previews

#Preview("Bubbles") {
    VStack(spacing: 12) {
        ChatMessageBubble(text: "Why does the quoted-string test fail?", role: .user)
        ChatMessageBubble(text: """
            The tokenizer keeps the **opening** quote but splits before the closing one:

            ```swift
            if character == "\\"" { isQuoted.toggle() }
            ```

            - Toggle after appending
            - Re-run `TokenizerTests`
            """, role: .assistant)
    }
    .padding()
    .frame(width: 560)
}
