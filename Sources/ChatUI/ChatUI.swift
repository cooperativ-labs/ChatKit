import ChatCore
import SwiftUI

/// Namespace for ChatKit's SwiftUI layer.
///
/// Views in this module read ChatCore values and emit intents. They never
/// reach a network, a store or the disk: the host app owns all of that.
public enum ChatUI {}
