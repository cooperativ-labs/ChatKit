# ChatKit

The chat interface shared by Latch Mobile and Overlord Mobile, as a Swift package. Each app bundles it and works on its own.

ChatKit decides how a conversation is shown and how a gesture feels. The host app decides which conversation this is and what a gesture does.

## Status

Released. `ChatCore` has the display values, the intents and the pure rules. `ChatUI` draws the whole conversation: transcript, notices, queued messages, requests and composer. Latch Mobile uses it for its chat screen, and Overlord Mobile for objective and freeform chats.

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
.package(url: "https://github.com/cooperativ-labs/ChatKit.git", exact: "1.1.0")
```

The host app turns its own data into a `ChatSnapshot`, binds the draft text, and handles each `ChatIntent`:

- A `ChatSnapshot` is everything on screen. Identifiers are scoped to its `conversationID` and must not change while a row streams.
- A `ChatControl` is absent, disabled with a reason, or enabled. An absent control leaves no gap.
- `ChatSnapshot.footer` says what the bottom shows: the composer, the pending request in its place, or why the conversation is read-only.
- An intent reports a gesture and changes nothing. The host app re-checks the state before acting, and clears the draft only when it takes the message.
- File pickers, uploads and speech recognition stay in the host app. `ChatUI` only reports `pickFiles`, `removeFile` and `recording`.

`ChatConversation` draws the whole body. `ChatTranscript` and `ChatComposer` are its two parts, for a host app that needs one alone.

```swift
ChatConversation(
    snapshot: snapshot,
    draft: $draft,
    recordingLevel: { recorder.level },
    onFiles: stage,
    onIntent: handle
)
.chatColors(ChatColors(accent: .blue))
.chatTypography(ChatTypography(
    body: .init(regular: "Inter-Regular", medium: "Inter-Medium", semibold: "Inter-SemiBold", bold: "Inter-SemiBold"),
    monospace: .init(regular: "IBMPlexMono-Regular", medium: "IBMPlexMono-Medium", bold: "IBMPlexMono-Medium")
))
.chatEmptyMark { MyLogo() }
```

All three modifiers are optional. Without them the views use the system's colors and fonts.

- **Pasted files.** `onFiles` hands over what was pasted or dropped into the field, unread: load each file's `type` from its `provider`. It is called only while `attachments.pasting` is enabled.
- **Keyboard.** `ChatConversation` owns focus. It raises the keyboard on arrival only when the next move is the person's.
- **Fonts.** Register the faces in the host app and name them by role and weight. A face that is left out or cannot be found is drawn in the system font, so name one for every weight. Sizes always follow Dynamic Type.
- **Requests.** While one is pending, its controls take the composer's place. The composer comes back when it clears. The draft stays in the host app the whole time.
- **Half-written answers** are kept by request and dropped when `conversationID` changes.
- **Chrome.** `FloatingControl` draws a host app's own floating buttons in the composer's glass.

### Quoting a reply

Off unless the host app turns it on. A host that opts in binds a quote beside the draft and sets `ChatComposerState.quoting`:

```swift
composer.quoting = ChatQuoting(control: .enabled, messageByteLimit: 16 * 1024)

ChatConversation(snapshot: snapshot, draft: $draft, quote: $quote, onIntent: handle)
```

- Selecting part of an agent's reply then offers **Ask about this** in the system's edit menu, beside Copy and the rest. Prose, headings, lists, Markdown quotes and the body of a code block can be quoted, one contiguous range in one block. The person's own messages, opening context, tool and event rows, request cards, tables, a code block's label and its Copy button cannot.
- The quote is a `ChatQuote`: exactly the selected characters, with indentation, tabs and emoji kept, link labels without their targets, and leading and trailing line breaks dropped. A selection over `excerptByteLimit` (2 KiB of UTF-8 by default) is offered disabled, asking for less. A menu offered before the text changed, the conversation changed or a request arrived does nothing.
- The composer shows it above the field, read-only and removable on its own. Typing and dictation change only the question. ChatKit drops the quote when `conversationID` changes or the conversation turns read-only.
- Send emits `ChatIntent.send` with the typed question in `text` and the quote in `quote`. Write the body with `message.body`, or `ChatQuoteFormat.body(question:quote:)`, and check the snapshot again with `quoting.sendingProblem(...)` before taking it. Clear the draft and the quote together, and only once the message is taken.
- A quoted question needs written text, no files and no slash command, and goes only directly: Send is off, with the reason, while the host would queue it, and Steer is hidden. Nothing is clipped to fit `messageByteLimit`.

```text
Quoted excerpt
>     let count = 2
>     publish(count)

Why is count published here?
```

The identifiers in a `ChatQuote` are for scoping it on this device. They are not written into the body.

## Develop

```sh
swift build
swift test
xcodebuild build -scheme ChatKit-Package -destination 'generic/platform=iOS Simulator'
```

`Gallery/ChatKitGallery.xcodeproj` draws ChatKit with no host app behind it. Run it to see each state, or open `GalleryApp.swift` for previews. Its UI tests tap the controls and read back every intent:

```sh
xcodebuild test -project Gallery/ChatKitGallery.xcodeproj -scheme ChatKitGallery \
  -destination 'platform=iOS Simulator,name=iPhone 17' -parallel-testing-enabled NO
```

To try a change in an app before releasing it, make a workspace that holds the app's project and this folder. Xcode then uses this copy in place of the pinned version. Keep the workspace out of both repositories.

Both apps can draw the same scenes. Compare them after any change to a layout:

```sh
(cd ../Latch/apps/LatchMobile && Tools/chat-screenshots.sh --theme matched --out /tmp/chat/latch)
(cd ../OverlordMobile && scripts/chat-screenshots.sh --theme matched --out /tmp/chat/overlord)
swift Scripts/compare-screenshots.swift /tmp/chat/compared /tmp/chat/latch /tmp/chat/overlord
```

## Versions

Within a major version `ChatCore` only adds. A change to `ChatUI` alone is a minor or patch release. A breaking change to `ChatCore` is a major release.

A minor release may add a case to a `ChatCore` enum, so end a `switch` over one outside this package with `@unknown default`. New properties come with a default value.

## Release

1. Run `swift test` and the gallery's UI tests. Choose the version by the rules above.
2. Commit, push `main` and wait for CI.
3. Tag that commit with the bare version and push the tag. There is no `v` prefix.

   ```sh
   git tag 1.0.1 && git push origin 1.0.1
   ```

A pushed tag is never moved or deleted: both apps record its commit, and a build that finds another one under the same name fails.

### Move an app to it

Each app pins one exact version and moves when it is ready. Neither needs the other to move first.

| App | Project |
| --- | --- |
| Latch Mobile | `apps/LatchMobile/App/LatchMobile.xcodeproj` |
| Overlord Mobile | `Overlord.xcodeproj` |

1. In Xcode, select the project, open Package Dependencies, and set ChatKit's exact version. In the file itself that is `version` under `XCRemoteSwiftPackageReference "ChatKit"`.
2. Resolve with `xcodebuild -resolvePackageDependencies -project <project> -scheme <scheme>`. Commit `project.pbxproj` and the `Package.resolved` beside it together. `Package.resolved` must name ChatKit once, with the tag's commit.
3. In Latch, also run `swift package --package-path apps/LatchMobile update ChatKit`, so the package's own tests use the same version. `LatchMobileDictation.xcworkspace` has a `Package.resolved` of its own: resolve it too, with `-workspace`. Resolve both without `LATCH_DICTATIONKIT=0`, which removes DictationKit from the file.
4. Run the app's tests and compare the screenshots.

`LatchChatAdapter` accepts any `ChatCore` 1.x. A minor or patch release therefore needs no new Latch kit archive, and Overlord Mobile keeps the one it has. A major release does: move the adapter's range in `apps/LatchMobile/Package.swift` and `apps/LatchMobile/Tools/Distribution/Package.swift`, publish a kit, and move Overlord Mobile to the kit and to ChatKit in one change.

### Roll back

Set the app's exact version back to the last good tag, resolve, and commit the same two files. The other app is not affected, and nothing on a server or on a person's phone has to change: ChatKit stores nothing. An app already in people's hands needs a new build.

Then fix ChatKit forward, under a new version. If only one commit is bad, `git revert` it on `main` and release that.

Do not go below the lowest version `LatchChatAdapter` accepts, 1.0.0. Going back across a major version also means going back to the Latch kit that was built for it.

## License

MIT. See `LICENSE`.
