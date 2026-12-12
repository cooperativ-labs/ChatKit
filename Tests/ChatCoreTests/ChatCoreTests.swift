import ChatCore
import XCTest

final class ChatCoreTests: XCTestCase {
    func testModuleBuildsWithoutAHostApp() {
        XCTAssertFalse(ChatCore.supportedPlatforms.isEmpty)
    }
}
