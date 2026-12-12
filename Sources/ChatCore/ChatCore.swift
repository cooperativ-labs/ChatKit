import Foundation

/// Namespace for ChatKit's Foundation-only layer.
///
/// Nothing here imports SwiftUI or UIKit, and nothing names a host app's
/// types. Display values, stable identifiers, supported actions and pure
/// interaction rules live in this module.
public enum ChatCore {
    /// The platforms ChatCore is built and tested on.
    public static let supportedPlatforms = ["iOS 17", "macOS 14"]
}
