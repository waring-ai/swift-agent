//
//  HighlightedText.swift
//  SwiftAgentUI
//

import SwiftUI

/// Selectable text with ranges given in UTF-8 bytes tinted, such as a section's parameter values.
struct HighlightedText: View {
    let text: String
    let highlights: [TextHighlight]
    var isMonospaced = false

    var body: some View {
        Text(TextHighlight.attributed(text, highlights: highlights))
            .font(isMonospaced ? .system(.callout, design: .monospaced) : .callout)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
