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
.package(url: "https://github.com/cooperativ-labs/ChatKit.git", exact: "1.2.0")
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
- **Streaming replies.** Send every snapshot of a reply under the same message ID, as full text. ChatKit matches each one against the last, so a block that did not change keeps its view, and the reader's selection and focus in it stay put. A selection in a list, fence or paragraph that is still growing also stays, as long as the selected words do not change. If they do, the selection is cleared rather than moved onto other words. "Copied" on a code block lasts only while the block still shows the code that was copied. Send snapshots as fast as they arrive: a reply's first text is drawn at once, and after that ChatKit parses each newer snapshot off the main thread and draws at most one every 33 ms, always ending on the newest. A result parsed from older text never replaces a correction. A reader at the tail is kept there once the new text is drawn, and when a correction makes the reply shorter. The newest turn is laid out in full while older turns stay lazy, so a reply that grows or shrinks by thousands of points cannot leave the transcript blank. Long blocks stay cheap as they grow: a code block is measured only where it changed and drawn only where it is on screen, and a table measures only its new cells, so a 4,096-line fence or a 400-row table costs about as much per update as its newest lines.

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

### Contextual message actions

`ChatActionMenu.actions(for:in:screen:)` gives presenters an ordered list with shared labels, symbols, disabled reasons and confirmation text. The snapshot supplies the conversation, permissions and queue controls. The presenter supplies whether the draft contains words, whether a quote is staged and whether tool details are already shown.

A host that keeps the default policy gets **Copy message**, **Copy code**, **Copy text** and tool **Show details**, including in read-only conversations. ChatKit performs these actions locally. Queue controls keep their existing intents and host responsibilities.

To offer **Use as draft** on the person's earlier plain prompts, set `snapshot.messageActions.useAsDraft = .enabled` in the snapshot passed to `ChatConversation`. The control defaults to `.absent`. The action appears in the **Message** edit-menu group and in the prompt's VoiceOver actions. With words already in the draft, ChatKit asks before adding the prompt. Cancel emits nothing.

When handling `ChatIntent.useAsDraft(messageID:text:)`, recheck current conversation access, verify that the message still exists as a plain prompt with matching text, and confirm the draft can accept it. Then update the draft with `ChatDraft.appending(_:to:)`. The helper appends after a blank line when the draft already has words. Submitting the resulting draft is a separate user action.

### Queue, Steer and Stop while the agent works

The host app owns the queue: its order, flushing, every change and reconciliation. ChatKit describes what the host reports and emits one intent per tap.

- **Send** starts a turn now. A late tap stays a Send: if the host can no longer take it, refuse it rather than queueing it.
- **Queue** waits for the next turn, and the button says Queue. `ChatSubmitControl.mode` says where: `.queueOnHost` or `.queueOnDevice`. Files never wait on this device. The host may hold them in its own queue when `submit.files` is enabled. `ChatComposerLayout.primaryAction` keeps saying Queue while the button is off.
- **Steer** sends text into the turn `ChatTurnControls.turnID` names. It is drawn only beside Queue, never with files or a quote. Absent means steering is not offered. A disabled `turn.steer`, such as "Checking access", keeps it drawn with that reason.
- **Stop** is `turn.cancel` exactly, whatever the draft or the waiting rows hold.
- A line above the field says when a tap takes effect (`timingHint`), and why a drawn button is off (`explanations`). The buttons wrap onto a second line where they do not fit.
- Each `ChatWaitingMessage` may say where it waits (`location`) and what is under way (`activity`). Older hosts leave them `.unknown` and `.waiting`, and nothing extra is shown.
- A draft sent into the running turn and not yet confirmed is a `ChatPendingSteer` in `snapshot.pendingSteers`, keyed by the host's operation ID. It is never counted among the waiting messages. A refused or uncertain steer becomes a `ChatOperation`.
- `snapshot.waitingSummary` gives the count, the next message, a shared location and any failures.

The waiting messages sit under a header with their count. It starts open and folds away; folded, it keeps the next message, changes under way and failures in sight. Folding belongs to the view: it lasts for one conversation, starts over once nothing waits, and sends nothing. The list scrolls past a share of the conversation's height, smaller while a request is on screen. At accessibility text sizes with the keyboard up only the header shows, and tapping it puts the keyboard away.

ChatKit turns row controls off, with a reason, where the screen rules them out. It never turns one on:

- A row whose `activity` is not `.waiting` offers nothing until the change settles.
- While a request has the composer's place, Steer and Edit are off. Delete stays.
- Edit is off while files or a quote are staged, during dictation and while a message is being submitted.

Edit with words already in the draft asks "Add to the end of your draft?" first. Cancel sends nothing. Agreeing emits one `editWaiting`; the host app withdraws the message and, only if that succeeds, appends it after a blank line without submitting. The question is withdrawn if the message leaves or can no longer be edited. The host app still checks everything again: what is on screen can be out of date.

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

### Measure streaming

`ChatReplay` holds deterministic streaming workloads: mixed Markdown paced and in bursts, a 4,096-line Swift fence, a 400-row table, corrections, structural edits, a conversation switch, loss of access and a Unicode corpus. The fence and the table also come capped as Latch Hub caps a long message (`fence-closed-capped`, `table-large-capped`): once past 16 KiB each snapshot keeps the start and a sliding end, so it rewrites the reply instead of extending it. It is Foundation-only, so a host app can replay the same snapshots through its own mapping. The gallery replays one when launched with `-replay <workload>` and writes a JSON report of stage times, main-thread turns, frames, freshness, memory, viewport drift, selection and fidelity against one-shot `ChatMarkdown`.

```sh
Scripts/streaming-replay.sh --udid <simulator id> --out /tmp/chat-replay
Scripts/streaming-replay.sh --udid <device id> --device --team <team id> --out /tmp/chat-replay
```

The stage timings come from `ChatRenderProbe`, reached only through `@_spi(ChatReplay) import ChatUI`. It is off unless a sink is set and is not part of ChatKit's interface. The gallery's `ReplayUITests` cover what needs a person's hands: scrolling away and selecting, and Copy on a growing fence. Launched with `-identityCheck`, the gallery selects a phrase, replaces the reply around it and checks the text views on screen: blocks inserted, removed or duplicated above it, table promotion, growing lists, fences and paragraphs, truncation, corrections, edits to the selected words and a larger text size. `IdentityUITests` runs those cases and checks Copy feedback on a fence that changes.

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

`LatchChatAdapter` requires `ChatCore` 1.2.0 or later, below 2.0.0 (`from: "1.2.0"`): 1.2.0 is the first with where a queued message waits and what is being done to it (`location`, `activity`, `pendingSteers`) and with `offWindowPendingRequest`, so no earlier 1.x resolves. Latch Mobile's own pin is 1.2.0. A later minor or patch release needs no new Latch kit archive unless the adapter starts using what it adds, and Overlord Mobile keeps the one it has. A major release does: move the adapter's range in `apps/LatchMobile/Package.swift` and `apps/LatchMobile/Tools/Distribution/Package.swift`, publish a kit, and move Overlord Mobile to the kit and to ChatKit in one change.

### Taking the queue changes

The queue header, the labelled Queue button, `location`, `activity`, `pendingSteers`, `offWindowPendingRequest` and the layout values above are released in 1.2.0. They are not in 1.1.0. They only add to `ChatCore`.

- **A host that changes nothing** compiles against it: every new property and parameter has a default. It gets the new header, button and explanations from `ChatUI`. Move its exact pin when ready.
- **A host that sets** `location`, `activity`, `pendingSteers` or `offWindowPendingRequest` needs 1.2.0 or later. Both Latch manifests (`apps/LatchMobile/Package.swift` and `apps/LatchMobile/Tools/Distribution/Package.swift`) already require `from: "1.2.0"`, so Latch needs no further range change for them. Overlord Mobile moves its ChatKit pin to 1.2.0 with its kit.
- To try something that is not yet tagged, use the workspace described under Develop. Do not commit a path or branch dependency to either app.

### Taking contextual message actions

The Message submenu in selectable prompts and replies copies the original message text, including Markdown in replies. In a fenced code block it also offers Copy code, which keeps indentation and leaves out the fence markers. When quoting is offered, Ask about this comes first. The newest reply has a Copy button below it when the conversation is out of the working phase.

Hold a tool’s title or status for details and Copy text. Hold a queued message for Copy text and its available queue controls. ChatKit exposes enabled actions as named accessibility actions on the text or status itself. Copy text on a failed send writes to the pasteboard and still emits the existing operation intent. Copy and tool inspection are available in read-only conversations.

Contextual message actions are on `main` but not in any tag: 1.2.0 does not have them. They are meant for the next minor release, which has not been tagged, so do not pin 1.2.0 expecting them. A host that sets them needs that release, and in Latch the adapter's lower bound moves to it in both manifests when the adapter first uses what it adds. Existing snapshot initializer calls retain the default policy. Hosts with exhaustive intent switches should handle the new case when updating their pin, including hosts that leave the policy off.

### Roll back

Set the app's exact version back to the last good tag, resolve, and commit the same two files. The other app is not affected, and nothing on a server or on a person's phone has to change: ChatKit stores nothing. An app already in people's hands needs a new build.

Then fix ChatKit forward, under a new version. If only one commit is bad, `git revert` it on `main` and release that.

Do not go below 1.2.0, the lowest version `LatchChatAdapter` accepts. Going back across a major version also means going back to the Latch kit that was built for it.

## License

MIT. See `LICENSE`.
