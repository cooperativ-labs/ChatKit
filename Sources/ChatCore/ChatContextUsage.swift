/// How much of the model's context window is in use.
public struct ChatContextUsage: Equatable, Sendable {
    /// How close the context is to full.
    public enum Level: Equatable, Sendable {
        case normal
        /// Three quarters or more.
        case high
        /// Nine tenths or more.
        case nearlyFull
    }

    /// From 0 to 100.
    public let percent: Int

    public init(percent: Int) {
        self.percent = min(max(percent, 0), 100)
    }

    public var fraction: Double { Double(percent) / 100 }

    public var level: Level {
        if percent >= 90 { .nearlyFull } else if percent >= 75 { .high } else { .normal }
    }
}
