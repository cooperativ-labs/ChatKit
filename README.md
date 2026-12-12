# ChatKit

The chat interface shared by Latch Mobile and Overlord Mobile, as a Swift package. Each app bundles it and works on its own.

ChatKit decides how a conversation is shown and how a gesture feels. The host app decides which conversation this is and what a gesture does.

## Status

`ChatCore` is complete for a first release: the display values, the intents and the pure rules. `ChatUI` draws the transcript, notices, queued messages and requests. The composer has not been moved in yet, so the host app still supplies it.

## Products

| Product | Depends on | Holds |
| --- | --- | --- |
| `ChatCore` | Foundation | Display values, stable identifiers, supported actions and pure interaction rules. |
| `ChatUI` | `ChatCore`, SwiftUI, UIKit | The views, their layout, typography, animations and accessibility. |

Neither product depends on Latch, Overlord, DictationKit or a transport. ChatKit writes nothing to disk and never sends anything itself.

## Requirements

iOS 17 or macOS 14, and Swift tools 5.9 or later.

## Use

```swift
.package(url: "https://github.com/cooperativ-labs/ChatKit.git", exact: "0.3.0")
```

Releases below 1.0.0 may change any value.

The host app turns its own data into a `ChatSnapshot`, binds the draft text, and handles each `ChatIntent`:

- A `ChatSnapshot` is everything on screen. Identifiers are scoped to its `conversationID` and must not change while a row streams.
- A `ChatControl` is absent, disabled with a reason, or enabled. An absent control leaves no gap.
- `ChatSnapshot.footer` says what the bottom shows: the composer, the pending request in its place, or why the conversation is read-only.
- An intent reports a gesture and changes nothing. The host app re-checks the state before acting, and clears the draft only when it takes the message.
- Pasted files are not display values. The field in `ChatUI` will hand them over apart from the intents.

`ChatConversation` draws the whole body; `ChatTranscript` is the reading part alone. `ChatComposer` is reserved.

```swift
ChatConversation(snapshot: snapshot, onIntent: handle) { composerState in
    MyComposer(state: composerState, draft: $draft)
}
.chatColors(ChatColors(accent: .blue))
.chatTypography(ChatTypography(
    body: .init(regular: "Inter-Regular", medium: "Inter-Medium", semibold: "Inter-SemiBold", bold: "Inter-SemiBold"),
    monospace: .init(regular: "IBMPlexMono-Regular", medium: "IBMPlexMono-Medium", bold: "IBMPlexMono-Medium")
))
.chatEmptyMark { MyLogo() }
```

All three modifiers are optional. Without them the views use the system's colors and fonts.

- **Fonts.** Register the faces in the host app and name them by role and weight. A face that is left out or cannot be found is drawn in the system font, so name one for every weight. Sizes always follow Dynamic Type.
- **Requests.** While one is pending, its controls take the composer's place. The composer comes back when it clears. The draft stays in the host app the whole time.
- **Half-written answers** are kept by request and dropped when `conversationID` changes.

## Develop

```sh
swift build
swift test
xcodebuild build -scheme ChatKit-Package -destination 'generic/platform=iOS Simulator'
```

## Versions

Within a major version `ChatCore` only adds. A change to `ChatUI` alone is a minor or patch release. A breaking change to `ChatCore` is a major release.

A minor release may add a case to a `ChatCore` enum, so end a `switch` over one outside this package with `@unknown default`. New properties come with a default value.

## License

MIT. See `LICENSE`.
