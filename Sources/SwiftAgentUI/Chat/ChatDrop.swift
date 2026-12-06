//
//  ChatDrop.swift
//  SwiftAgentUI
//
//  Files and images dragged onto a chat, read from their item providers as
//  files on disk.
//

import Foundation
import UniformTypeIdentifiers

/// Reads what was dropped on a chat as files: Finder items as they are, and images that come as bytes alone (from a
/// browser or a screenshot thumbnail) written to a temporary file first.
enum ChatDrop {
    /// One dropped item as a file. A temporary file is the caller's to remove once read.
    struct Item: Sendable, Equatable {
        let url: URL
        let isTemporary: Bool
    }

    /// The types a chat accepts dropped.
    static let types: [UTType] = [.fileURL, .image]

    /// The files `providers` hold, in order, skipping any that can't be read.
    static func items(from providers: [NSItemProvider]) async -> [Item] {
        var items: [Item] = []
        for provider in providers {
            if let item = await item(from: provider) {
                items.append(item)
            }
        }
        return items
    }

    // MARK: - Private

    private static func item(from provider: NSItemProvider) async -> Item? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = await fileURL(from: provider) {
            return Item(url: url, isTemporary: false)
        }
        let imageType = provider.registeredTypeIdentifiers
            .compactMap(UTType.init)
            .first { $0.conforms(to: .image) }
        guard let imageType else { return nil }
        return await imageFile(from: provider, type: imageType).map { Item(url: $0, isTemporary: true) }
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url?.isFileURL == true ? url : nil)
            }
        }
    }

    /// The image's bytes copied out of the provider's own temporary file, which only lasts the callback.
    private static func imageFile(from provider: NSItemProvider, type: UTType) async -> URL? {
        let name = (provider.suggestedName ?? "Dropped Image") + "." + (type.preferredFilenameExtension ?? "png")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftAgentUI-Drops", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { source, _ in
                guard let source else { return continuation.resume(returning: nil) }
                let destination = directory.appendingPathComponent(name)
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: source, to: destination)
                    continuation.resume(returning: destination)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
