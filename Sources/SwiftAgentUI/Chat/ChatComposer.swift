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
///
/// While `allowsAttachments`, files and images can be attached with the paperclip or dropped on the composer. With a
/// `workspace`, folders can be attached too, and each is handed to the workspace and attached as a part that refers
/// to its path there (see `ChatWorkspace`); without one, each file is attached with its bytes.
public struct ChatComposer: View {
    /// The largest file the attach button reads.
    public static let maxAttachmentBytes = 20 * 1_024 * 1_024

    @Binding private var text: String
    @Binding private var attachments: [ChatContentPart]
    private let isWorking: Bool
    private let placeholder: String
    private let allowsAttachments: Bool
    private let workspace: (any ChatWorkspace)?
    /// Items dropped somewhere else on the chat for the composer to attach, such as on `AgentChatView`'s transcript.
    private var droppedElsewhere: Binding<[ChatDrop.Item]> = .constant([])
    private let onSend: () -> Void
    private let onStop: () -> Void

    @State private var isImporting = false
    @State private var isDropTargeted = false
    @State private var pendingImports = 0
    @State private var importProblem: String?
    @FocusState private var isFocused: Bool
    @Environment(\.isFloatingModalPresented) private var isModalPresented

    public init(
        text: Binding<String>,
        attachments: Binding<[ChatContentPart]> = .constant([]),
        isWorking: Bool = false,
        placeholder: String = "Message",
        allowsAttachments: Bool = false,
        workspace: (any ChatWorkspace)? = nil,
        onSend: @escaping () -> Void,
        onStop: @escaping () -> Void = {}
    ) {
        _text = text
        _attachments = attachments
        self.isWorking = isWorking
        self.placeholder = placeholder
        self.allowsAttachments = allowsAttachments
        self.workspace = workspace
        self.onSend = onSend
        self.onStop = onStop
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !attachments.isEmpty || pendingImports > 0 {
                attachmentRow
            }
            if let importProblem {
                ChatImportProblem(message: importProblem) {
                    self.importProblem = nil
                }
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
                .strokeBorder(borderColor, lineWidth: isDropTargeted ? 2 : 1)
        )
        .onDrop(of: allowsAttachments ? ChatDrop.types : [], isTargeted: $isDropTargeted) { providers in
            Task { await add(ChatDrop.items(from: providers)) }
            return true
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: Self.importableTypes(hasWorkspace: workspace != nil),
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                Task { await add(urls.map { ChatDrop.Item(url: $0, isTemporary: false) }) }
            }
        }
        // In a floating modal, which stays alive while hidden: take focus as it shows, and never keep it hidden.
        .onAppear {
            if isModalPresented { isFocused = true }
        }
        .onChange(of: isModalPresented) { isPresented in
            isFocused = isPresented
        }
        .onChange(of: droppedElsewhere.wrappedValue) { items in
            guard !items.isEmpty else { return }
            droppedElsewhere.wrappedValue = []
            Task { await add(items) }
        }
    }

    // MARK: - Configuring

    /// The composer attaching what is dropped into `items`, emptying it as it takes them.
    func attaching(droppedElsewhere items: Binding<[ChatDrop.Item]>) -> ChatComposer {
        var composer = self
        composer.droppedElsewhere = items
        return composer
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
                if pendingImports > 0 {
                    ProgressView()
                        .controlSize(.small)
                        .help("Adding files")
                }
            }
        }
    }

    // MARK: - Helpers

    private var canSend: Bool {
        pendingImports == 0 && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    private var borderColor: Color {
        if isDropTargeted {
            return .accentColor
        }
        return Color.secondary.opacity(isFocused ? 0.45 : 0.2)
    }

    /// Attaches `items`, copied into the workspace when there is one, and says which couldn't be added.
    private func add(_ items: [ChatDrop.Item]) async {
        guard allowsAttachments, !items.isEmpty else { return }
        pendingImports += items.count
        var problems: [String] = []
        for item in items {
            do {
                attachments.append(try await attachment(for: item.url))
            } catch {
                let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                problems.append("\(item.url.lastPathComponent): \(reason)")
            }
            if item.isTemporary {
                try? FileManager.default.removeItem(at: item.url.deletingLastPathComponent())
            }
            pendingImports -= 1
        }
        importProblem = problems.isEmpty ? nil : "Couldn't add " + problems.joined(separator: "; ")
    }

    private func attachment(for url: URL) async throws -> ChatContentPart {
        guard let workspace else {
            guard let part = Self.attachment(for: url) else { throw ImportError.unreadable }
            return part
        }
        let isScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isScoped { url.stopAccessingSecurityScopedResource() }
        }
        let byteCount = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let path = try await workspace.importFile(at: url)
        return ChatWorkspaceTags.part(forPath: path, byteCount: byteCount, maxImageBytes: Self.maxAttachmentBytes)
    }

    private func send() {
        guard canSend, !isWorking else { return }
        onSend()
    }

    /// What the attach button lets the person choose: folders too when there is a workspace, which takes them by
    /// path, but only files without one, since a folder has no bytes to attach.
    static func importableTypes(hasWorkspace: Bool) -> [UTType] {
        hasWorkspace ? [.item, .folder] : [.item]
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

// MARK: - Supporting Types

extension ChatComposer {
    private enum ImportError: LocalizedError {
        case unreadable

        var errorDescription: String? {
            switch self {
            case .unreadable:
                "It can't be read, or it's larger than \(ChatComposer.maxAttachmentBytes / 1_048_576) MB."
            }
        }
    }
}

/// Why files dropped or attached weren't added, with a button to dismiss it.
private struct ChatImportProblem: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Dismiss")
        }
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
