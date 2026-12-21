//
//  ChatWorkspace.swift
//  SwiftAgentUI
//
//  Where a chat keeps the files the person drops or attaches, and how a
//  message tags them so the agent can find them again by path.
//

import Foundation
import SwiftAgent
import UniformTypeIdentifiers

/// Where a chat keeps the files the person drops into it or attaches, so the agent can read them later by path.
///
/// With a workspace, the composer copies each file in as it is added and holds it as a part that refers to its path,
/// `.image(.reference(path))` or `.file(.reference(path))`. `AgentChatView` sends it tagged as `@path` on the
/// message's last line (see `ChatWorkspaceTags`), so the agent can name it and open it with the host's tools.
/// Images also travel as image parts that refer to the file, which the host resolves to bytes before a request leaves
/// (see `ChatMessage.resolvingReferences(_:)`); other files travel as their tag alone.
public protocol ChatWorkspace: Sendable {
    /// Copies the file at `url` into the workspace and returns its path there: relative to the workspace and
    /// without whitespace, since a tag ends at the first space.
    ///
    /// `url` may be a folder, attached with the paperclip or dropped. The workspace decides whether to copy it or
    /// keep a reference to it where it is, and returns the path the agent should know it by.
    func importFile(at url: URL) async throws -> String
}

/// How a message tags the workspace files sent with it: a last line such as
/// `Workspace files: @router-export.rsc @screenshot.png`.
public enum ChatWorkspaceTags {
    /// What the tag line starts with.
    public static let prefix = "Workspace files:"

    /// The prompt that sends `text` with `attachments`: the text with a line tagging each workspace file, the
    /// workspace images as parts that refer to them, and attachments that carry their own bytes or URL as they are.
    public static func prompt(text: String, attachments: [ChatContentPart]) -> [ChatContentPart] {
        let paths = attachments.compactMap(workspacePath)
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !paths.isEmpty {
            let line = ([prefix] + paths.map { "@" + $0 }).joined(separator: " ")
            body = body.isEmpty ? line : body + "\n\n" + line
        }
        let parts = attachments.filter { part in
            guard workspacePath(of: part) != nil else { return true }
            if case .image = part { return true }
            return false
        }
        return (body.isEmpty ? [] : [.text(body)]) + parts
    }

    /// What `prompt(text:attachments:)` made `prompt` from: the person's text without the tag line, and every
    /// attachment, the tagged files that travelled as their tag alone included, so a composer can offer it to edit.
    public static func draft(from prompt: [ChatContentPart]) -> (text: String, attachments: [ChatContentPart]) {
        var lines = prompt.compactMap(\.text).joined(separator: "\n").components(separatedBy: "\n")
        var paths: [String] = []
        if let last = lines.last, last.hasPrefix(prefix) {
            paths = last.dropFirst(prefix.count)
                .split(separator: " ")
                .filter { $0.hasPrefix("@") && $0.count > 1 }
                .map { String($0.dropFirst()) }
            lines.removeLast()
        }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = prompt.filter { $0.attachment != nil }
        let tagged = paths.map { path in
            attachments.first { workspacePath(of: $0) == path } ?? .file(reference(to: path))
        }
        let others = attachments.filter { part in
            guard let path = workspacePath(of: part) else { return true }
            return !paths.contains(path)
        }
        return (text, tagged + others)
    }

    /// The part that refers to the workspace file at `path`: an image part for an image no larger than
    /// `maxImageBytes`, which the host sends the model to look at, otherwise a file part.
    public static func part(forPath path: String, byteCount: Int?, maxImageBytes: Int) -> ChatContentPart {
        let attachment = reference(to: path)
        let isImage = UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: .image) == true
        guard isImage, let byteCount, byteCount <= maxImageBytes else { return .file(attachment) }
        return .image(attachment)
    }

    // MARK: - Helpers

    private static func reference(to path: String) -> ChatAttachment {
        let type = UTType(filenameExtension: (path as NSString).pathExtension)
        return .reference(
            path,
            mimeType: type?.preferredMIMEType ?? "application/octet-stream",
            name: (path as NSString).lastPathComponent
        )
    }

    private static func workspacePath(of part: ChatContentPart) -> String? {
        guard case .reference(let path)? = part.attachment?.source else { return nil }
        return path
    }
}
