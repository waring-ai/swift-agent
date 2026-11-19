//
//  ChatContent.swift
//  SwiftAgent
//
//  What a message says beyond text: images and files, wherever they live. A
//  message's content is a list of parts; text-only messages keep a single
//  text part and encode as a plain string, as they always have.
//

import Foundation

/// An image or file in a message. `source` says where its bytes are: a URL,
/// the bytes themselves, or a reference only the host understands (such as an
/// uploaded asset's id), which a host resolves before sending the message
/// anywhere that can't read it (see `ChatMessage.resolvingReferences(_:)`).
public struct ChatAttachment: Sendable, Equatable, Hashable {
    public enum Source: Sendable, Equatable, Hashable {
        case url(URL)
        case data(Data)
        case reference(String)
    }

    public var source: Source
    /// The attachment's media type, such as `image/png`. The OpenAI wire has no
    /// place for it on an image URL, so it isn't kept there.
    public var mimeType: String?
    /// The file's name. The OpenAI wire keeps it for files only.
    public var name: String?

    public init(source: Source, mimeType: String? = nil, name: String? = nil) {
        self.source = source
        self.mimeType = mimeType
        self.name = name
    }

    public static func url(_ url: URL, mimeType: String? = nil, name: String? = nil) -> ChatAttachment {
        ChatAttachment(source: .url(url), mimeType: mimeType, name: name)
    }

    public static func data(_ data: Data, mimeType: String, name: String? = nil) -> ChatAttachment {
        ChatAttachment(source: .data(data), mimeType: mimeType, name: name)
    }

    public static func reference(_ id: String, mimeType: String? = nil, name: String? = nil) -> ChatAttachment {
        ChatAttachment(source: .reference(id), mimeType: mimeType, name: name)
    }
}

/// One part of a message's content.
public enum ChatContentPart: Sendable, Equatable, Hashable {
    case text(String)
    case image(ChatAttachment)
    case file(ChatAttachment)

    public var text: String? {
        if case .text(let text) = self { return text }
        return nil
    }

    public var attachment: ChatAttachment? {
        switch self {
        case .text: return nil
        case .image(let attachment), .file(let attachment): return attachment
        }
    }
}

// MARK: - Codable

/// Parts are written as OpenAI content parts: `text`, `image_url` (a data URL
/// for bytes) and `file` (`file_data` as a data URL, with its `filename`).
/// Two forms have no OpenAI equivalent and are Swift-agent's own: a file at a
/// URL (`file.file_url`) and a host reference (`x_reference`). Hosts that send
/// messages to an OpenAI endpoint resolve those first.
extension ChatContentPart: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, text, image_url, file, x_reference
    }

    private struct ImageURL: Codable {
        var url: String
    }

    private struct File: Codable {
        var filename: String?
        var file_data: String?
        var file_url: String?
        var mime_type: String?
    }

    private struct Reference: Codable {
        var id: String
        var kind: String
        var mime_type: String?
        var name: String?
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "text":
            self = .text(try container.decode(String.self, forKey: .text))
        case "image_url":
            let image = try container.decode(ImageURL.self, forKey: .image_url)
            self = .image(try Self.attachment(url: image.url, mimeType: nil, name: nil, in: container, key: .image_url))
        case "file":
            let file = try container.decode(File.self, forKey: .file)
            guard let url = file.file_data ?? file.file_url else {
                throw DecodingError.dataCorruptedError(
                    forKey: .file, in: container, debugDescription: "A file part needs file_data or file_url."
                )
            }
            self = .file(try Self.attachment(url: url, mimeType: file.mime_type, name: file.filename,
                                             in: container, key: .file))
        case "x_reference":
            let reference = try container.decode(Reference.self, forKey: .x_reference)
            let attachment = ChatAttachment.reference(reference.id, mimeType: reference.mime_type, name: reference.name)
            self = reference.kind == "file" ? .file(attachment) : .image(attachment)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container, debugDescription: "Unsupported content part type '\(type)'."
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let text):
            try container.encode("text", forKey: .type)
            try container.encode(text, forKey: .text)
        case .image(let attachment), .file(let attachment):
            let isFile = if case .file = self { true } else { false }
            switch attachment.source {
            case .reference(let id):
                try container.encode("x_reference", forKey: .type)
                try container.encode(Reference(id: id, kind: isFile ? "file" : "image",
                                               mime_type: attachment.mimeType, name: attachment.name),
                                     forKey: .x_reference)
            case .url(let url) where !isFile:
                try container.encode("image_url", forKey: .type)
                try container.encode(ImageURL(url: url.absoluteString), forKey: .image_url)
            case .data(let data) where !isFile:
                try container.encode("image_url", forKey: .type)
                try container.encode(ImageURL(url: Self.dataURL(data, mimeType: attachment.mimeType)), forKey: .image_url)
            case .url(let url):
                try container.encode("file", forKey: .type)
                try container.encode(File(filename: attachment.name, file_url: url.absoluteString,
                                          mime_type: attachment.mimeType), forKey: .file)
            case .data(let data):
                try container.encode("file", forKey: .type)
                try container.encode(File(filename: attachment.name,
                                          file_data: Self.dataURL(data, mimeType: attachment.mimeType)), forKey: .file)
            }
        }
    }

    private static func dataURL(_ data: Data, mimeType: String?) -> String {
        "data:\(mimeType ?? "application/octet-stream");base64,\(data.base64EncodedString())"
    }

    /// An attachment read from a URL string: a `data:` URL becomes its bytes and media type.
    private static func attachment(
        url string: String,
        mimeType: String?,
        name: String?,
        in container: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys
    ) throws -> ChatAttachment {
        if string.hasPrefix("data:") {
            guard let comma = string.firstIndex(of: ","),
                  case let header = string[string.index(string.startIndex, offsetBy: 5)..<comma],
                  header.hasSuffix(";base64"),
                  let data = Data(base64Encoded: String(string[string.index(after: comma)...])) else {
                throw DecodingError.dataCorruptedError(
                    forKey: key, in: container, debugDescription: "Only base64 data URLs are supported."
                )
            }
            let type = header.dropLast(";base64".count)
            return .data(data, mimeType: type.isEmpty ? (mimeType ?? "application/octet-stream") : String(type), name: name)
        }
        guard let url = URL(string: string) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Invalid URL.")
        }
        return .url(url, mimeType: mimeType, name: name)
    }
}
