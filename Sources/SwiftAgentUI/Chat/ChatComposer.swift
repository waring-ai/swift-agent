//
//  ChatComposer.swift
//  SwiftAgentUI
//
//  Where the person writes to the agent: a growing text field, attached
//  files, and one button that sends or, while the agent works, stops it.
//

import SwiftAgent
import SwiftUI
import UniformTypeIdentifiers

/// A message field with attachments and a send or stop button. The host sends `text` and `attachments` in
/// `onSend` and clears them.
public struct ChatComposer: View {
    /// The largest file the attach button reads.
    public static let maxAttachmentBytes = 20 * 1_024 * 1_024

    @Binding private var text: String
    @Binding private var attachments: [ChatContentPart]
    private let isWorking: Bool
    private let placeholder: String
    private let allowsAttachments: Bool
    private let onSend: () -> Void
    private let onStop: () -> Void

    @State private var isImporting = false
    @FocusState private var isFocused: Bool
    @Environment(\.isFloatingModalPresented) private var isModalPresented

    public init(
        text: Binding<String>,
        attachments: Binding<[ChatContentPart]> = .constant([]),
        isWorking: Bool = false,
        placeholder: String = "Message",
        allowsAttachments: Bool = false,
        onSend: @escaping () -> Void,
        onStop: @escaping () -> Void = {}
    ) {
        _text = text
        _attachments = attachments
        self.isWorking = isWorking
        self.placeholder = placeholder
        self.allowsAttachments = allowsAttachments
        self.onSend = onSend
        self.onStop = onStop
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !attachments.isEmpty {
                attachmentRow
            }
            HStack(alignment: .bottom, spacing: 8) {
                if allowsAttachments {
                    Button {
                        isImporting = true
                    } label: {
                        Image(systemName: "paperclip")
                            .font(.title3)
                    }
                    .buttonStyle(.borderless)
                    .help("Attach files")
                }
                TextField(placeholder, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($isFocused)
                    .onSubmit(send)
                    .padding(.vertical, 3)
                actionButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.secondary.opacity(isFocused ? 0.45 : 0.2))
        )
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                attachments += urls.compactMap(Self.attachment(for:))
            }
        }
        // In a floating modal, which stays alive while hidden: take focus as it shows, and never keep it hidden.
        .onAppear {
            if isModalPresented { isFocused = true }
        }
        .onChange(of: isModalPresented) { isPresented in
            isFocused = isPresented
        }
    }

    // MARK: - Parts

    @ViewBuilder
    private var actionButton: some View {
        if isWorking {
            Button(action: onStop) {
                Image(systemName: "stop.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.escape, modifiers: [])
            .help("Stop the agent")
        } else {
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.borderless)
            .disabled(!canSend)
            .help("Send")
        }
    }

    private var attachmentRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(attachments.enumerated()), id: \.offset) { index, part in
                    if let attachment = part.attachment {
                        ChatAttachmentChip(attachment: attachment) {
                            attachments.remove(at: index)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    private func send() {
        guard canSend, !isWorking else { return }
        onSend()
    }

    /// The file at `url` as an image or file part carrying its bytes; nil when it can't be read or is too large.
    static func attachment(for url: URL) -> ChatContentPart? {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isScoped { url.stopAccessingSecurityScopedResource() }
        }
        guard let data = try? Data(contentsOf: url), data.count <= maxAttachmentBytes else { return nil }
        let type = UTType(filenameExtension: url.pathExtension)
        let attachment = ChatAttachment.data(
            data,
            mimeType: type?.preferredMIMEType ?? "application/octet-stream",
            name: url.lastPathComponent
        )
        return type?.conforms(to: .image) == true ? .image(attachment) : .file(attachment)
    }
}

// MARK: - Previews

#Preview("Composer") {
    VStack(spacing: 16) {
        ChatComposer(text: .constant(""), allowsAttachments: true, onSend: {})
        ChatComposer(
            text: .constant("Why does the quoted-string test fail?"),
            attachments: .constant([.file(.reference("asset-7", mimeType: "text/plain", name: "failure.log"))]),
            isWorking: true,
            onSend: {}
        )
    }
    .padding()
    .frame(width: 520)
}
