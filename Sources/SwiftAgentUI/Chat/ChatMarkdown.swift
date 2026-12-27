//
//  ChatMarkdown.swift
//  SwiftAgentUI
//
//  Agents answer in Markdown. SwiftUI's Text renders inline Markdown only,
//  so tables and fenced code get their own views. List bullets and headings
//  are rewritten into forms inline Markdown can show.
//

import Foundation

/// Reads the blocks in an agent's Markdown reply.
enum ChatMarkdown {
    enum Block: Equatable {
        case prose(String)
        case table(ChatMarkdownTable)
        case code(String, language: String?)
    }

    /// An unclosed fence runs to the end, even if its contents look like a table.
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

        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
        while let line = lines.popFirst() {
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
            } else if let table = ChatMarkdownTable(header: line, remaining: &lines) {
                flushProse()
                blocks.append(.table(table))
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
        return inline(lines.joined(separator: "\n"))
    }

    /// Cells can start with literal markers like "#1" or "- " without becoming headings or lists.
    static func inline(_ text: String) -> AttributedString {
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
