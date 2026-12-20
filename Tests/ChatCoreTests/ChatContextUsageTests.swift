@testable import ChatCore
import XCTest

final class ChatContextUsageTests: XCTestCase {
    func testPercentStaysWithinTheMeter() {
        XCTAssertEqual(ChatContextUsage(percent: -4).percent, 0)
        XCTAssertEqual(ChatContextUsage(percent: 140).percent, 100)
        XCTAssertEqual(ChatContextUsage(percent: 25).fraction, 0.25)
    }

    func testLevelsStartAtThreeQuartersAndNineTenths() {
        XCTAssertEqual([0, 74, 75, 89, 90, 100].map { ChatContextUsage(percent: $0).level },
                       [.normal, .normal, .high, .high, .nearlyFull, .nearlyFull])
    }

    func testAHostThatReportsNothingDrawsNothing() {
        let snapshot = ChatSnapshot(conversationID: "c", phase: .idle, input: .composer(ChatComposerState()))
        XCTAssertNil(snapshot.modelName)
        XCTAssertNil(snapshot.contextUsage)
    }
}
