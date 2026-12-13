import ChatCore
import XCTest
@testable import ChatUI

/// Half-written answers belong to one request in one conversation.
final class ChatAnswerDraftsTests: XCTestCase {
    func testARequestThatTakesAnothersPlaceStartsEmpty() {
        var drafts = ChatAnswerDrafts()
        drafts["c", "one"].reply = "Because"
        XCTAssertEqual(drafts["c", "two"], ChatAnswerDraft())
        drafts["c", "two"].reply = "Other"
        XCTAssertEqual(drafts["c", "one"].reply, "Because", "the first finds its own again")
    }

    func testAnotherConversationSeesNothingEvenWithTheSameRequestIdentifier() {
        var drafts = ChatAnswerDrafts()
        drafts["c", "one"].reply = "Because"
        XCTAssertEqual(drafts["d", "one"], ChatAnswerDraft())
        drafts["d", "one"].reply = "Other"
        XCTAssertEqual(drafts["c", "one"], ChatAnswerDraft(), "and the first conversation's are gone once another is written in")
    }
}
