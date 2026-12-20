import ChatCore
import SwiftUI

/// The session's model, context fill and other facts, above the input. One
/// row where it fits; stacked where large type or a narrow screen needs it.
struct ChatSessionBar: View {
    let modelName: String?
    let contextUsage: ChatContextUsage?
    let facts: String?

    @Environment(\.chatColors) private var colors

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                gauges
                factsText.fixedSize()
            }
            VStack(spacing: 2) {
                HStack(spacing: 8) { gauges }
                factsText
            }
        }
        .chatFont(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
    }

    @ViewBuilder
    private var gauges: some View {
        if let modelName {
            Text(modelName)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
                .accessibilityLabel("Model")
                .accessibilityValue(modelName)
                .accessibilityIdentifier("conversation.model")
        }
        if let contextUsage {
            HStack(spacing: 4) {
                Capsule()
                    .fill(.quaternary)
                    .overlay(alignment: .leading) {
                        GeometryReader { track in
                            Capsule()
                                .fill(fill(contextUsage.level))
                                .frame(width: track.size.width * contextUsage.fraction)
                        }
                    }
                    .frame(width: 44, height: 6)
                // The number keeps the reading from resting on color or length.
                Text("\(contextUsage.percent)%").monospacedDigit().fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Context used")
            .accessibilityValue("\(contextUsage.percent) percent")
            .accessibilityIdentifier("conversation.contextMeter")
        }
    }

    @ViewBuilder
    private var factsText: some View {
        if let facts {
            Text(facts).accessibilityIdentifier("conversation.sessionFacts")
        }
    }

    private func fill(_ level: ChatContextUsage.Level) -> Color {
        switch level {
        case .normal: colors.accent
        case .high: colors.attention
        case .nearlyFull: colors.failure
        }
    }
}
