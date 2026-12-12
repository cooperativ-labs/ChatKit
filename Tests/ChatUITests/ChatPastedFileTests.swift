import UniformTypeIdentifiers
import XCTest
@testable import ChatUI

/// Which pasted or dropped items the composer hands over as files.
final class ChatPastedFileTests: XCTestCase {
    func testAScreenshotAttachesAsItsImageType() {
        XCTAssertEqual(
            ChatPastedFile.type(for: [UTType.png.identifier]),
            .png
        )
    }

    /// Safari's copied image carries its link too; the image is what was meant.
    func testAnImageWithALinkStillAttaches() {
        XCTAssertEqual(
            ChatPastedFile.type(for: [UTType.url.identifier, UTType.jpeg.identifier]),
            .jpeg
        )
    }

    func testPlainTextAndLinksPasteAsText() {
        XCTAssertNil(ChatPastedFile.type(for: [UTType.utf8PlainText.identifier]))
        XCTAssertNil(ChatPastedFile.type(for: [UTType.url.identifier]))
        XCTAssertNil(ChatPastedFile.type(for: [UTType.rtf.identifier, UTType.plainText.identifier]))
    }

    func testFilesAttachUnderTheirContentType() {
        XCTAssertEqual(
            ChatPastedFile.type(for: [UTType.fileURL.identifier, UTType.pdf.identifier]),
            .pdf
        )
        XCTAssertEqual(
            ChatPastedFile.type(for: [UTType.quickTimeMovie.identifier]),
            .quickTimeMovie
        )
    }

    /// A bare file URL names a file without carrying its bytes.
    func testABareFileURLIsNotAnAttachment() {
        XCTAssertNil(ChatPastedFile.type(for: [UTType.fileURL.identifier]))
    }
}
