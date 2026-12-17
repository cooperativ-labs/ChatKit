import UIKit

/// Walks of the live view hierarchy, shared by the Gallery's harnesses.
@MainActor
enum GalleryViewTree {
    /// Every view of `type` at or under `roots`, parents before children and
    /// siblings in their order. A root that is itself a `V` is included.
    static func allViews<V: UIView>(of type: V.Type, in roots: [UIView]) -> [V] {
        var found: [V] = []
        var stack: [UIView] = roots.reversed()
        while let view = stack.popLast() {
            if let match = view as? V { found.append(match) }
            stack.append(contentsOf: view.subviews.reversed())
        }
        return found
    }
}
