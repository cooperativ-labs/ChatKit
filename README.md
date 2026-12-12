# ChatKit

The chat interface shared by Latch Mobile and Overlord Mobile, as a Swift package. Each app bundles it and works on its own.

ChatKit decides how a conversation is shown and how a gesture feels. The host app decides which conversation this is and what a gesture does.

## Status

`ChatCore` holds the pure rules: composer layout, tail following, Markdown parsing, harness envelopes and tool names. The display values and the views have not been moved in yet.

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
.package(url: "https://github.com/cooperativ-labs/ChatKit.git", exact: "0.1.0")
```

Releases below 1.0.0 may change any value.

## Develop

```sh
swift build
swift test
xcodebuild build -scheme ChatKit-Package -destination 'generic/platform=iOS Simulator'
```

## Versions

Within a major version `ChatCore` only adds. A change to `ChatUI` alone is a minor or patch release. A breaking change to `ChatCore` is a major release.

## License

MIT. See `LICENSE`.
