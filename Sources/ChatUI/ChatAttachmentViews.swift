import ChatCore
import SwiftUI
import UniformTypeIdentifiers

/// Staged files as a row of chips above the field, each with a remove
/// control, and the reason a send with them failed.
struct ChatAttachmentStrip: View {
    let tray: ChatAttachmentTray
    let onIntent: (ChatIntent) -> Void

    @Environment(\.chatColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !tray.items.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(tray.items) { item in
                            ChatAttachmentChip(attachment: item) { onIntent(.removeFile(id: item.id)) }
                        }
                    }
                    // Room for the remove badge, which overhangs each chip.
                    .padding(.top, 6)
                    .padding(.trailing, 6)
                }
                .accessibilityIdentifier("conversation.composer.attachments")
            }
            if let failure = tray.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .chatFont(.caption)
                    .foregroundStyle(colors.failure)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("conversation.composer.attachmentError")
            }
        }
    }
}

private struct ChatAttachmentChip: View {
    let attachment: ChatAttachmentPreview
    let remove: () -> Void

    private let side: CGFloat = 56

    var body: some View {
        preview
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.chatSeparator, lineWidth: 0.5)
            }
            .overlay {
                if attachment.progress == .uploading {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(.black.opacity(0.35))
                        ProgressView().tint(.white)
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if attachment.remove.isOffered {
                    Button(action: remove) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .gray)
                    }
                    .buttonStyle(.plain)
                    .disabled(!attachment.remove.isEnabled)
                    .offset(x: 6, y: -6)
                    .accessibilityLabel("Remove \(attachment.name)")
                    .accessibilityHint(attachment.remove.disabledReason ?? "")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(attachment.name)
    }

    @ViewBuilder
    private var preview: some View {
        if let image = attachment.thumbnail.flatMap(Image.init(chatData:)) {
            image
                .resizable()
                .scaledToFill()
        } else {
            VStack(spacing: 2) {
                Image(systemName: attachment.kind == .image ? "photo" : "doc")
                    .font(.system(size: 18))
                Text(attachment.name)
                    // Fixed, like the chip it has to fit.
                    .font(.system(size: 9))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 3)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.secondary.opacity(0.12))
        }
    }
}

private extension Image {
    init?(chatData data: Data) {
        #if canImport(UIKit)
        guard let image = UIImage(data: data) else { return nil }
        self.init(uiImage: image)
        #else
        guard let image = NSImage(data: data) else { return nil }
        self.init(nsImage: image)
        #endif
    }
}

// MARK: - Pasted files

/// A file pasted or dropped into the composer's field. Nothing has been read
/// yet: the host app loads `type` from `provider` and stages the result.
public struct ChatPastedFile {
    public let provider: NSItemProvider
    /// The representation to load.
    public let type: UTType

    /// Nil when the item should be treated as text.
    init?(_ provider: NSItemProvider) {
        guard let type = Self.type(for: provider.registeredTypeIdentifiers) else { return nil }
        self.provider = provider
        self.type = type
    }

    /// The type an item is staged under, or nil when it should be treated as
    /// text. Images always attach: a screenshot or a photo copied from Safari
    /// can carry a link alongside it, and the image is what was meant. Anything
    /// else with a text or web-link rendition (rich text, a copied URL) pastes
    /// as text; what remains is a file such as a PDF or a video.
    static func type(for identifiers: [String]) -> UTType? {
        let types = identifiers.compactMap { UTType($0) }
        if let image = types.first(where: { $0.conforms(to: .image) }) { return image }
        let hasTextRendition = types.contains { type in
            type.conforms(to: .text) || (type.conforms(to: .url) && !type.conforms(to: .fileURL))
        }
        if hasTextRendition { return nil }
        if let movie = types.first(where: { $0.conforms(to: .movie) }) { return movie }
        // A bare file URL names a file but is not its bytes; the content type
        // listed beside it is what can actually be loaded.
        return types.first { $0.conforms(to: .data) && !$0.conforms(to: .fileURL) }
    }
}
