#if canImport(UIKit)
import ChatCore
import ChatReplay
import SwiftUI
import UIKit
import XCTest
@testable import ChatUI

/// A code block on screen: drawn by a TextKit 1 text view, framed exactly as
/// that view measures its text while the code grows, is corrected or changes
/// size, and keeping a selection in lines that did not change.
@MainActor
final class ChatCodeBlockLayoutTests: XCTestCase {
    @Observable
    final class Model {
        var code = ""
        var size = DynamicTypeSize.large
    }

    struct Host: View {
        let model: Model
        var body: some View {
            ScrollView {
                ChatCodeBlock(language: "swift", code: model.code)
            }
            .environment(\.dynamicTypeSize, model.size)
        }
    }

    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }

    private func host(_ model: Model) -> UIView {
        let controller = UIHostingController(rootView: Host(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        return controller.view
    }

    private func settle(_ root: UIView) {
        for _ in 0..<3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            root.setNeedsLayout()
            root.layoutIfNeeded()
        }
    }

    private func codeView(in view: UIView) -> UITextView? {
        if let text = view as? UITextView { return text }
        for subview in view.subviews {
            if let found = codeView(in: subview) { return found }
        }
        return nil
    }

    /// The frame the view's own measurement gives: as wide as the widest
    /// line plus a point, as tall as the view says, rounded up.
    private func expected(_ view: UITextView) -> CGSize {
        let text = view.attributedText ?? NSAttributedString()
        let used = text.boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).width
        let width = ceil(used) + 1
        return CGSize(width: width, height: ceil(view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
    }

    func testGrowingCorrectedAndResizedCodeIsFramedAsItsViewMeasuresIt() throws {
        let model = Model()
        let full = String(ChatReplayFixtures.fenceCode().prefix(20_000)) + "\n// 🚀 日本語\n"
        model.code = String(full.prefix(300))
        let root = host(model)
        settle(root)
        let view = try XCTUnwrap(codeView(in: root))
        XCTAssertNil(view.textLayoutManager, "code is drawn by TextKit 1")
        XCTAssertEqual(view.bounds.size, expected(view))

        // Select part of the first line; it must stay while lines follow.
        view.selectedRange = NSRange(location: 1, length: 10)
        let selected = (view.text as NSString).substring(with: view.selectedRange)

        var end = 300
        while end < full.count {
            end = min(full.count, end + 4_000)
            model.code = String(full.prefix(end))
            settle(root)
            XCTAssertIdentical(codeView(in: root), view, "the same view grows")
            XCTAssertEqual(view.text, model.code)
            XCTAssertEqual(view.bounds.size, expected(view), "\(end) characters")
            XCTAssertEqual((view.text as NSString).substring(with: view.selectedRange), selected)
        }

        // A correction that shortens it, then a larger text size.
        model.code = String(full.prefix(1_000)) + "\n"
        settle(root)
        XCTAssertEqual(view.text, model.code)
        XCTAssertEqual(view.bounds.size, expected(view))
        model.size = .accessibility3
        settle(root)
        XCTAssertEqual(view.bounds.size, expected(view))
    }
}
#endif
