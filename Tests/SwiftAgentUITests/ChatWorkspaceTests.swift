import SwiftAgent
@testable import SwiftAgentUI
import XCTest

final class ChatWorkspaceTagsTests: XCTestCase {
    func testPromptTagsWorkspaceFilesAndSendsOnlyImagesAsParts() {
        let image = ChatWorkspaceTags.part(forPath: "screenshot.png", byteCount: 1_000, maxImageBytes: 10_000)
        let log = ChatWorkspaceTags.part(forPath: "router.log", byteCount: 1_000, maxImageBytes: 10_000)
        let inline = ChatContentPart.file(.data(Data([1]), mimeType: "application/pdf", name: "inline.pdf"))

        let prompt = ChatWorkspaceTags.prompt(text: "  Why is this failing?\n", attachments: [image, log, inline])

        XCTAssertEqual(prompt, [
            .text("Why is this failing?\n\nWorkspace files: @screenshot.png @router.log"),
            image,
            inline
        ])
        guard case .image(let attachment) = image else { return XCTFail("expected an image part") }
        XCTAssertEqual(attachment, .reference("screenshot.png", mimeType: "image/png", name: "screenshot.png"))
    }

    func testPromptWithOnlyFilesIsTheTagLine() {
        let log = ChatWorkspaceTags.part(forPath: "router.log", byteCount: 10, maxImageBytes: 10_000)

        XCTAssertEqual(ChatWorkspaceTags.prompt(text: " ", attachments: [log]), [.text("Workspace files: @router.log")])
        XCTAssertEqual(ChatWorkspaceTags.prompt(text: "Hi", attachments: []), [.text("Hi")])
    }

    func testOversizedOrUnsizedImagesTravelAsFiles() {
        let large = ChatWorkspaceTags.part(forPath: "huge.jpg", byteCount: 20_001, maxImageBytes: 20_000)
        let unsized = ChatWorkspaceTags.part(forPath: "photo.heic", byteCount: nil, maxImageBytes: 20_000)

        guard case .file(let attachment) = large, case .file = unsized else { return XCTFail("expected file parts") }
        XCTAssertEqual(attachment.mimeType, "image/jpeg")
    }

    func testDraftRestoresTextAndEveryTaggedFile() {
        let image = ChatWorkspaceTags.part(forPath: "screenshot.png", byteCount: 1_000, maxImageBytes: 10_000)
        let log = ChatWorkspaceTags.part(forPath: "router.log", byteCount: 1_000, maxImageBytes: 10_000)
        let inline = ChatContentPart.image(.data(Data([1]), mimeType: "image/gif", name: "inline.gif"))
        let prompt = ChatWorkspaceTags.prompt(text: "Line one\nLine two", attachments: [image, log, inline])

        let draft = ChatWorkspaceTags.draft(from: prompt)

        XCTAssertEqual(draft.text, "Line one\nLine two")
        XCTAssertEqual(draft.attachments, [image, log, inline])
        XCTAssertEqual(ChatWorkspaceTags.prompt(text: draft.text, attachments: draft.attachments), prompt)
    }

    func testDraftLeavesUntaggedPromptsAsTheyAre() {
        let draft = ChatWorkspaceTags.draft(from: [.text("Workspace files are where?")])

        XCTAssertEqual(draft.text, "Workspace files are where?")
        XCTAssertEqual(draft.attachments, [])
    }
}
