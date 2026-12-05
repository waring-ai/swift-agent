//
//  ChatMarkdown.swift
//  SwiftAgentUI
//
//  Agents answer in Markdown. SwiftUI's Text renders inline Markdown only,
//  so fenced code blocks are split out to show as code, and list bullets and
//  headings are rewritten into forms inline Markdown can show.
//

import Foundation

/// Reads an agent's Markdown into prose and code blocks.
enum ChatMarkdown {
    enum Block: Equatable {
        case prose(String)
        case code(String, language: String?)
    }

    /// `text` split into prose and fenced code blocks, in order. An unclosed fence runs to the end.
    static func blocks(in text: String) -> [Block] {
        var blocks: [Block] = []
        var prose: [Substring] = []
        var code: [Substring] = []
        var language: String?
        var isInCode = false

        func flushProse() {
            let joined = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty {
                blocks.append(.prose(joined))
            }
            prose = []
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if isInCode {
                    blocks.append(.code(code.joined(separator: "\n"), language: language))
                    code = []
                    isInCode = false
                } else {
                    flushProse()
                    let tag = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    language = tag.isEmpty ? nil : tag
                    isInCode = true
                }
            } else if isInCode {
                code.append(line)
            } else {
                prose.append(line)
            }
        }
        if isInCode {
            blocks.append(.code(code.joined(separator: "\n"), language: language))
        }
        flushProse()
        return blocks
    }

    /// `prose` with its inline Markdown applied, bullets drawn as "•" and headings in bold.
    static func attributed(_ prose: String) -> AttributedString {
        let lines = prose.split(separator: "\n", omittingEmptySubsequences: false).map(rewrite)
        let text = lines.joined(separator: "\n")
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    private static func rewrite(_ line: Substring) -> String {
        let indent = line.prefix { $0 == " " }
        let rest = line.dropFirst(indent.count)
        if rest.hasPrefix("- ") || rest.hasPrefix("* ") {
            return indent + "• " + rest.dropFirst(2)
        }
        if rest.hasPrefix("#") {
            let title = rest.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? String(line) : "**\(title)**"
        }
        return String(line)
    }
}
