//
//  TextHighlight.swift
//  SwiftAgentUI
//
//  Ranges of a text to mark, given as SwiftAgent gives them: UTF-8 byte
//  offsets, as parameter placements and manifest segments are. Ranges that
//  fall outside the text or inside a character are dropped rather than drawn
//  in the wrong place.
//

import SwiftUI

/// A range of a text to mark, in UTF-8 bytes.
struct TextHighlight: Sendable, Equatable {
    var start: Int
    var length: Int
    var color: Color
    /// What the range is, shown as its help tag.
    var label: String

    /// `text` with each highlight's range tinted. Overlapping highlights take the later one's colour.
    static func attributed(_ text: String, highlights: [TextHighlight]) -> AttributedString {
        var attributed = AttributedString(text)
        for highlight in highlights {
            guard let range = range(of: highlight, in: text),
                  let attributedRange = Range(range, in: attributed) else { continue }
            attributed[attributedRange].backgroundColor = highlight.color.opacity(0.22)
            attributed[attributedRange].foregroundColor = highlight.color
        }
        return attributed
    }

    /// Where `highlight` falls in `text`, or nil when it doesn't fall on character boundaries inside it.
    static func range(of highlight: TextHighlight, in text: String) -> Range<String.Index>? {
        let utf8 = text.utf8
        guard highlight.start >= 0, highlight.length >= 0, highlight.start + highlight.length <= utf8.count else {
            return nil
        }
        let from = utf8.index(utf8.startIndex, offsetBy: highlight.start)
        let to = utf8.index(from, offsetBy: highlight.length)
        guard let lower = String.Index(from, within: text), let upper = String.Index(to, within: text) else {
            return nil
        }
        return lower..<upper
    }
}
