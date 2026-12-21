//
//  AgentToolResult.swift
//  SwiftAgent
//
//  What a tool call returns to the model: text, and any images or files it
//  should see beside it. Text-only tools go on returning a String; a tool
//  that returns an image implements `callResult` and returns one of these.
//

import Foundation

/// What a tool call returns to the model: its text, and any images or files, in order.
///
/// The loop sends a result as the tool message's content parts, so a provider that accepts images in tool results
/// sees them there. For an endpoint whose tool messages carry only text, such as OpenAI's Chat Completions, a backend
/// moves them into a user message first (see `Array.movingToolAttachmentsToUserMessages()`).
///
/// A string literal is a text result, so `return "Saved."` works where a result is expected.
public struct AgentToolResult: Sendable, Equatable, Hashable {
    // MARK: - Properties

    public var parts: [ChatContentPart]

    // MARK: - Init

    public init(parts: [ChatContentPart]) {
        self.parts = parts
    }

    public init(text: String) {
        self.init(parts: [.text(text)])
    }

    /// A result of `text` followed by `attachments`, each sent as an image when its media type is an image type and
    /// as a file otherwise.
    public init(text: String? = nil, attachments: [ChatAttachment]) {
        let text = text.map { [ChatContentPart.text($0)] } ?? []
        self.init(parts: text + attachments.map(Self.part(for:)))
    }

    // MARK: - Factories

    public static func text(_ text: String) -> AgentToolResult {
        AgentToolResult(text: text)
    }

    /// An image, after an optional caption that tells the model what it is looking at.
    public static func image(_ attachment: ChatAttachment, caption: String? = nil) -> AgentToolResult {
        AgentToolResult(parts: (caption.map { [.text($0)] } ?? []) + [.image(attachment)])
    }

    /// An image from its bytes, such as a PNG a tool rendered, after an optional caption.
    public static func image(_ data: Data, mimeType: String, caption: String? = nil) -> AgentToolResult {
        image(.data(data, mimeType: mimeType), caption: caption)
    }

    /// A file, such as a PDF, after an optional caption.
    public static func file(_ attachment: ChatAttachment, caption: String? = nil) -> AgentToolResult {
        AgentToolResult(parts: (caption.map { [.text($0)] } ?? []) + [.file(attachment)])
    }

    // MARK: - Reading

    /// The result's text parts, joined with newlines: what a caller that reads only text sees.
    public var text: String {
        parts.compactMap(\.text).joined(separator: "\n")
    }

    /// The result's images and files, in order.
    public var attachments: [ChatAttachment] {
        parts.compactMap(\.attachment)
    }

    /// The text with a label for each image or file, such as `[image: chart.png]`, for traces and logs that show a
    /// result as one line of text.
    public var summary: String {
        var pieces = text.isEmpty ? [] : [text]
        for part in parts {
            switch part {
            case .text:
                continue
            case .image(let attachment):
                pieces.append("[image: \(Self.label(for: attachment))]")
            case .file(let attachment):
                pieces.append("[file: \(Self.label(for: attachment))]")
            }
        }
        return pieces.joined(separator: " ")
    }

    /// The parts a tool message carries: never none, since providers expect a tool result to have content.
    var messageParts: [ChatContentPart] {
        parts.isEmpty ? [.text("")] : parts
    }

    // MARK: - Helpers

    private static func part(for attachment: ChatAttachment) -> ChatContentPart {
        (attachment.mimeType ?? "").hasPrefix("image/") ? .image(attachment) : .file(attachment)
    }

    private static func label(for attachment: ChatAttachment) -> String {
        if let name = attachment.name {
            return name
        }
        if case .url(let url) = attachment.source, !url.lastPathComponent.isEmpty {
            return url.lastPathComponent
        }
        return attachment.mimeType ?? "attachment"
    }
}

// MARK: - ExpressibleByStringLiteral

extension AgentToolResult: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
    public init(stringLiteral value: String) {
        self.init(text: value)
    }
}
