//
//  ContextDocument.swift
//  SwiftAgentGallery
//
//  An `AgentContext` as a JSON file, for exporting a scenario's conversation
//  as a fixture that tests, previews or the gallery itself can open.
//

import SwiftAgent
import SwiftUI
import UniformTypeIdentifiers

/// A conversation written as pretty-printed JSON.
struct ContextDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]

    let context: AgentContext

    init(context: AgentContext) {
        self.context = context
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        context = try OpenedContext.decode(data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(context))
    }
}
