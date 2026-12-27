//
//  ChatMarkdownTable.swift
//  SwiftAgentUI
//

import Foundation

/// A pipe table with column alignment specified by its delimiter row.
struct ChatMarkdownTable: Equatable {
    enum Alignment: Equatable {
        case leading
        case center
        case trailing

        init?(_ delimiter: String) {
            var rule = delimiter[...]
            let left = rule.first == ":"
            let right = rule.last == ":"
            if left { rule = rule.dropFirst() }
            if right { rule = rule.dropLast() }
            guard !rule.isEmpty, rule.allSatisfy({ $0 == "-" }) else { return nil }

            self = right ? (left ? .center : .trailing) : .leading
        }
    }

    let header: [String]
    let alignments: [Alignment]
    let rows: [[String]]

    /// Consume lines only after a matching delimiter confirms the header is a table.
    init?(header line: Substring, remaining: inout ArraySlice<Substring>) {
        guard
            line.contains("|"),
            let delimiter = remaining.first,
            delimiter.contains("-"),
            let rules = Self.cells(in: delimiter),
            let header = Self.cells(in: line),
            header.count == rules.count
        else { return nil }

        let alignments = rules.compactMap(Alignment.init)
        guard alignments.count == header.count else { return nil }
        remaining.removeFirst()

        var rows: [[String]] = []
        while let next = remaining.first, let cells = Self.cells(in: next), cells.count == header.count {
            rows.append(cells)
            remaining.removeFirst()
        }

        self.header = header
        self.alignments = alignments
        self.rows = rows
    }

    // MARK: - Rows

    /// Only unescaped pipes outside inline code separate cells. Outer pipes are optional.
    private static func cells(in line: Substring) -> [String]? {
        guard line.contains("|") else { return nil }
        var rest = line[...]
        var cells: [String] = []
        var cell = ""
        var codeTicks = 0

        while let character = rest.popFirst() {
            switch character {
            case "\\" where rest.first == "|":
                cell.append("|")
                rest.removeFirst()
            case "\\" where codeTicks == 0 && !rest.isEmpty:
                cell.append(character)
                cell.append(rest.removeFirst())
            case "`":
                let ticks = 1 + rest.prefix { $0 == "`" }.count
                rest = rest.dropFirst(ticks - 1)
                cell.append(String(repeating: "`", count: ticks))
                if codeTicks == 0 {
                    codeTicks = ticks
                } else if codeTicks == ticks {
                    codeTicks = 0
                }
            case "|" where codeTicks == 0:
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            default:
                cell.append(character)
            }
        }

        guard !cells.isEmpty else { return nil }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        if cells.first == "" { cells.removeFirst() }
        if cells.last == "" { cells.removeLast() }
        return cells.isEmpty ? nil : cells
    }
}
