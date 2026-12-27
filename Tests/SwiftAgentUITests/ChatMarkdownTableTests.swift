import XCTest
@testable import SwiftAgentUI

final class ChatMarkdownTableTests: XCTestCase {
    func testServiceUsageTableBetweenParagraphs() throws {
        let blocks = ChatMarkdown.blocks(in: """
            Current RAM usage for **Local**:

            | Service / guest | RAM used |
            |---|---:|
            | Neo4j | 786.5 MiB |
            | Tailscale (`waring-tailscale-local`) | 582.2 MiB |

            Stopped guests have no current reading.
            """)

        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks.first, .prose("Current RAM usage for **Local**:"))
        let table = try XCTUnwrap(blocks.dropFirst().first?.table)
        XCTAssertEqual(table.header, ["Service / guest", "RAM used"])
        XCTAssertEqual(table.alignments, [.leading, .trailing])
        XCTAssertEqual(table.rows, [
            ["Neo4j", "786.5 MiB"],
            ["Tailscale (`waring-tailscale-local`)", "582.2 MiB"]
        ])
        XCTAssertEqual(blocks.last, .prose("Stopped guests have no current reading."))
    }

    func testOptionalPipesEmptyCellsAndInlineMarkdown() throws {
        let blocks = ChatMarkdown.blocks(in: #"""
            Issue | State | Notes
            :--- | :---: | ---:
            #1 | **Open** | a\|b
            | #2 | | `x | y` |
            | #3 | ``a`|b`` | |
            Done
            """#)

        let table = try XCTUnwrap(blocks.first?.table)
        XCTAssertEqual(table.alignments, [.leading, .center, .trailing])
        XCTAssertEqual(table.rows, [
            ["#1", "**Open**", "a|b"],
            ["#2", "", "`x | y`"],
            ["#3", "``a`|b``", ""]
        ])
        XCTAssertEqual(String(ChatMarkdown.inline("#1 **Open** `x | y`").characters), "#1 Open x | y")
        XCTAssertEqual(blocks.last, .prose("Done"))
    }

    func testPipesWithoutMatchingDelimiterStayInProse() {
        for text in [
            "Run a | b\nthen c | d",
            "A | B\n---",
            "A | B\n--- | --- | ---",
            "A | B\n--- | :",
            "A | B\n--- | --text",
            "Heading\n---"
        ] {
            XCTAssertEqual(ChatMarkdown.blocks(in: text), [.prose(text)])
        }
    }

    func testTablesAroundFencedCodeAndWindowsNewlines() {
        let text = "| A | B |\n|---|---|\n| 1 | 2 |"
        let message = "\(text)\n```markdown\n\(text)\n```\n\(text)\n```\n\(text)"
        let blocks = ChatMarkdown.blocks(in: message.replacingOccurrences(of: "\n", with: "\r\n"))

        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(blocks.first?.table?.rows, [["1", "2"]])
        XCTAssertEqual(blocks.dropFirst().first, .code(text, language: "markdown"))
        XCTAssertEqual(blocks.dropFirst(2).first, blocks.first)
        XCTAssertEqual(blocks.last, .code(text, language: nil))
    }
}

private extension ChatMarkdown.Block {
    var table: ChatMarkdownTable? {
        guard case .table(let table) = self else { return nil }
        return table
    }
}
