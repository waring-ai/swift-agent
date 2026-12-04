//
//  InspectorJSONView.swift
//  SwiftAgentUI
//
//  Any Encodable value as the JSON it encodes to, for when a host wants
//  exactly what is stored or sent rather than a reading of it.
//

import SwiftAgent
import SwiftUI

/// A value's JSON encoding, pretty-printed with sorted keys, selectable and copyable.
public struct InspectorJSONView: View {
    private let json: String

    public init(_ value: some Encodable) {
        json = Self.encode(value)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(ByteCountFormatter.string(fromByteCount: Int64(json.utf8.count), countStyle: .memory))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Pasteboard.copy(json)
                } label: {
                    Label("Copy JSON", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
            }
            .padding(8)
            Divider()
            ScrollView([.vertical, .horizontal]) {
                Text(json)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    static func encode(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            return String(decoding: try encoder.encode(value), as: UTF8.self)
        } catch {
            return "Could not encode: \(error)"
        }
    }
}

/// The system pasteboard, on either platform.
enum Pasteboard {
    @MainActor
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
