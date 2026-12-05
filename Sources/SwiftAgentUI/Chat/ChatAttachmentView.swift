//
//  ChatAttachmentView.swift
//  SwiftAgentUI
//
//  Images and files in a chat: images as thumbnails where their bytes or URL
//  can be read, everything else as a chip naming the file.
//

import SwiftAgent
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// An attachment as a chat shows it: a thumbnail for an image it can load, otherwise a chip with its name.
public struct ChatAttachmentView: View {
    private let attachment: ChatAttachment

    public init(_ attachment: ChatAttachment) {
        self.attachment = attachment
    }

    public var body: some View {
        if attachment.isImage, let image = attachment.dataImage {
            thumbnail(image)
        } else if attachment.isImage, case .url(let url) = attachment.source {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    thumbnail(image)
                } else {
                    ChatAttachmentChip(attachment: attachment)
                }
            }
        } else {
            ChatAttachmentChip(attachment: attachment)
        }
    }

    private func thumbnail(_ image: Image) -> some View {
        image
            .resizable()
            .scaledToFill()
            .frame(width: 160, height: 110)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .help(attachment.displayName)
    }
}

/// A file's icon and name in a capsule, with a remove button when `onRemove` is given.
public struct ChatAttachmentChip: View {
    private let attachment: ChatAttachment
    private let onRemove: (() -> Void)?

    public init(attachment: ChatAttachment, onRemove: (() -> Void)? = nil) {
        self.attachment = attachment
        self.onRemove = onRemove
    }

    public var body: some View {
        HStack(spacing: 5) {
            Image(systemName: attachment.isImage ? "photo" : "doc")
                .foregroundStyle(.secondary)
            Text(attachment.displayName)
                .lineLimit(1)
                .truncationMode(.middle)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Remove")
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.12), in: Capsule())
    }
}

/// A message's attachments in a row.
struct ChatAttachmentStrip: View {
    let attachments: [ChatAttachment]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
                ChatAttachmentView(attachment)
            }
        }
    }
}

extension ChatAttachment {
    var isImage: Bool { (mimeType ?? "").hasPrefix("image/") }

    var displayName: String {
        if let name {
            return name
        }
        if case .url(let url) = source, !url.lastPathComponent.isEmpty {
            return url.lastPathComponent
        }
        return mimeType ?? "Attachment"
    }

    /// The image the attachment's bytes hold, when it carries them.
    var dataImage: Image? {
        guard case .data(let data) = source else { return nil }
        #if os(macOS)
        return NSImage(data: data).map(Image.init(nsImage:))
        #else
        return UIImage(data: data).map(Image.init(uiImage:))
        #endif
    }
}
