import XCTest

@testable import ChatCore

/// Known, MCP and unknown tool names each get an honest presentation.
final class ChatToolCatalogTests: XCTestCase {
    // MARK: Tool catalog

    func testKnownToolsGetATitleAndSymbol() {
        let edit = ChatToolCatalog.descriptor(for: "MultiEdit")
        XCTAssertEqual(edit.title, "Edit")
        XCTAssertEqual(edit.symbolName, "pencil")
        XCTAssertEqual(ChatToolCatalog.descriptor(for: "Bash").title, "Bash")
        XCTAssertEqual(ChatToolCatalog.descriptor(for: "ScheduleWakeup").title, "Schedule wake-up")
    }

    func testMcpToolsAreTitledByToolAndAttributedToTheirServer() {
        let tool = ChatToolCatalog.descriptor(for: "mcp__claude-in-chrome__read_page")
        XCTAssertEqual(tool.title, "Read page")
        XCTAssertEqual(tool.provider, "claude-in-chrome")

        let hosted = ChatToolCatalog.descriptor(for: "mcp__claude_ai_Overlord__overlord_add_artifact")
        XCTAssertEqual(hosted.provider, "Overlord")
        XCTAssertEqual(hosted.title, "Overlord add artifact")
    }

    func testUnknownToolsKeepTheirName() {
        let unknown = ChatToolCatalog.descriptor(for: "FrobnicateV2")
        XCTAssertEqual(unknown.title, "FrobnicateV2")
        XCTAssertNil(unknown.provider)
        XCTAssertEqual(ChatToolCatalog.descriptor(for: "mcp__").title, "mcp__")
    }
}
