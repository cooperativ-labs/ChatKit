#if canImport(UIKit)
import UIKit

/// Lets the main run loop turn and lays `root` out, `passes` times over, so a
/// change made to the view tree has been applied before the test reads it.
@MainActor
func settleLayout(_ root: UIView, passes: Int = 1) {
    for _ in 0..<passes {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        root.setNeedsLayout()
        root.layoutIfNeeded()
    }
}
#endif
