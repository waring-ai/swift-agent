//
//  ExpandableText.swift
//  SwiftAgentUI
//
//  Context holds texts many pages long; laying all of them out at once makes
//  a transcript slow to scroll and hard to read. Long texts show their start
//  until asked.
//

import SwiftUI

/// Selectable text that shows its first `lineLimit` lines, and at most `limit` characters, until expanded.
struct ExpandableText: View {
    let text: String
    var limit = 1_200
    var lineLimit = 14
    var isMonospaced = false

    @State private var isExpanded = false

    var body: some View {
        let preview = Self.preview(of: text, characters: limit, lines: lineLimit)
        VStack(alignment: .leading, spacing: 4) {
            Text(isExpanded || preview == nil ? text : (preview ?? "") + "…")
                .font(isMonospaced ? .system(.callout, design: .monospaced) : .callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let preview {
                Button(isExpanded ? "Show less" : "Show all (\(text.count - preview.count) more characters)") {
                    isExpanded.toggle()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
        }
    }

    /// The start of `text` within both limits, or nil when the whole text fits.
    static func preview(of text: String, characters: Int, lines: Int) -> String? {
        var end = text.index(text.startIndex, offsetBy: characters, limitedBy: text.endIndex) ?? text.endIndex
        var newlines = 0
        var index = text.startIndex
        while index < end {
            if text[index] == "\n" {
                newlines += 1
                if newlines == lines {
                    end = index
                    break
                }
            }
            index = text.index(after: index)
        }
        return end == text.endIndex ? nil : String(text[..<end])
    }
}
