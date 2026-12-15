# ChatKit source-position candidate

The paused transcript saves a UTF-16 position in the rendered Markdown block at the reading guide. It uses the leading visible character of a wrapped line and the logical start of a code line. The Markdown renderer verifies the block identity and content before TextKit supplies the line's new position. Literal fences can grow or shrink after the saved line. Edited prose, ambiguous block mappings and unavailable text geometry use the existing item and row fallback. The vertical correction uses the transcript's measured viewport. The horizontal code scroller and selection APIs retain their existing ownership.

## Reproduce the candidate

The Overlord delivery includes a path and SHA-256 for the candidate archive. Extract it into an empty directory named `ChatKit`. The archive contains the full source from Git base `e9ebb480a61a6cef6cef2d039e707b48720c5902` plus the mission's reviewed overlay paths. Use the same extracted directory in each host. The archive is an uncommitted source snapshot.

```sh
shasum -a 256 "$CHATKIT_ARCHIVE"
mkdir -p "$CANDIDATE_DIR/ChatKit"
tar -xzf "$CHATKIT_ARCHIVE" -C "$CANDIDATE_DIR/ChatKit"
cd "$CANDIDATE_DIR/ChatKit"
shasum -a 256 -c CANDIDATE.sha256
swift test
xcodebuild -project Gallery/ChatKitGallery.xcodeproj -scheme ChatKitGallery \
  -destination "id=$SIMULATOR_UDID" -parallel-testing-enabled NO \
  -only-testing:ChatKitGalleryUITests/ReadingDriftUITests/testFixtureMatrix \
  -only-testing:ChatKitGalleryUITests/ReadingDriftUITests/testSourceMatrix \
  -only-testing:ChatKitGalleryUITests/ReadingDriftUITests/testRotation \
  -only-testing:ChatKitGalleryUITests/ReadingDriftUITests/testCustomFontRotation \
  -only-testing:ChatKitGalleryUITests/ReadingDriftUITests/testCodeRotation \
  -only-testing:ChatKitGalleryUITests/ReadingDriftUITests/testCustomFontCodeRotation \
  -only-testing:ChatKitGalleryUITests/ReadingDriftUITests/testCodeColumnRoundTrip \
  -only-testing:ChatKitGalleryUITests/ReadingDriftUITests/testCustomFontCodeColumnRoundTrip \
  -only-testing:ChatKitGalleryUITests/ReadingDriftUITests/testHorizontalPanDuringRestore test
```

The existing replay and report locations are documented in [ReadingDriftBaseline.md](ReadingDriftBaseline.md). The source matrix adds full/half/third/full column widths with a 160 pt floor, Large/AX3/Large, and insertion and removal above the anchored block in the same message during the five-second stream. `settledDrift` still tracks the fixture marker. `settledReadingCharacterDrift` tracks the independently identified leading character on its original line when the prose rewraps. `checkpoints` retain intermediate settled samples and the pan test records the nested horizontal offset.

## Simulator evidence

The Gallery ran on an iPhone 18 Pro and iPad (A16) with iOS 27.2 (24B8117) and Xcode 27.2. The original 12-case matrix and 10-case source matrix completed on both simulators. Those UI tests require a successful replay and evidence capture. The independent traces supply the geometry checks. The final reruns exercised the line-boundary changes separately and supersede the corresponding earlier measurements.

| Case | Finding |
| --- | --- |
| Local and fetched history, reused prepend hint, activity regrouping, footer thumbnail, request footer, tail streaming and concurrent prepend | In the repeated original matrix, the 10 unchanged-internal-layout cases on each device settled at the saved guide. Transient pagination displacement reached 2,484.5 pt. |
| Rotation | The code line and leading prose character stayed within 2 pt at the sampled checks at least 500 ms after both landscape rotations and both portrait returns, in both font configurations on each simulator. |
| Large → AX3 → Large | On the final source, the code line and leading prose character settled at 0 pt at both checkpoints on both devices, in both font configurations. The Gallery applied the different sizes through SwiftUI's Dynamic Type environment. |
| One-way column reflow | The leading prose character settled at 0 pt after narrowing on each device with both fonts. |
| Column width round trip | The final prose checkpoints settled at 0 pt at half, third and full width with both fonts on each device. The final iPad custom-font recheck passed twice after the driver gained a single retry for a verified layout rewind. Code width checkpoints earlier measured at most 0.5 pt. |
| Internal growth during 20 Hz streaming | The original source matrix kept code and prose at the guide after both growth and shrink above the anchor, on both devices with both font configurations. |
| Horizontal pan | After deceleration, the system-font fence held its horizontal offset at 211 pt on iPhone and 21 pt on iPad through the vertical correction. Line 87 settled at 0 pt drift on both. |

During the earlier source matrix, the settled code and prose positions could be off by a line after a font or width change. The diagnostic replay showed that the leading-edge TextKit hit landed on a character just before the wrap. The final sampler uses the rendered rectangles on both sides of that insertion. The independent probe keeps its own character measurement throughout the test.

The full macOS package suite passed 251 tests. The iPad's focused UIKit selection and anchor suite passed 20 tests. Extraction and the 11 anchor smoke tests passed from the candidate archive. An isolated earlier build selected the legacy UIKit driver on iOS 27.2 and settled within 2 pt on three fetched-history and prose reflow trials. Native iPad window management, an actual iOS 17 runtime, and both host integrations still need validation. The two-frame and visible-flash rollout gates remain open.

## Exercise both hosts locally

Use temporary host checkouts. Today both Xcode projects require ChatKit 1.2.0 at `eb90efeb0b46d07933e3ecc12b85c65416e78c9d`. In each project file, use an `XCLocalSwiftPackageReference` with `relativePath` pointing from the project directory to the extracted `ChatKit` folder. Keep the existing package reference ID and product dependencies. Point the adapter's SwiftPM manifest at the same folder using `.package(path: "/absolute/path/to/ChatKit")`. Check the resolved packages in the build output for a single ChatKit source.

| Host | Project and adapter manifest | Entry points |
| --- | --- | --- |
| Latch | `apps/LatchMobile/App/LatchMobile.xcodeproj` and `apps/LatchMobile/Package.swift` | `ChatView`, `ConversationScreen` and `LatchChatAdapter` |
| Overlord Mobile | `Overlord.xcodeproj` and the installed local `Vendor/LatchMobile/Package.swift` in the temporary host checkout | Objective and freeform sessions in `ObjectiveConversationView` |

Use the existing pinned native kit in Overlord Mobile. The candidate changes ChatUI internals, so the ChatCore and adapter interfaces used by the kit are compatible by inspection. Companion integration and rollout validation are separate from the Gallery replay. To return to the released setup, restore each project's remote reference, the adapter manifest and the original `Package.resolved`. The Overlord host can reinstall its original verified vendor kit to restore the manifest. Each host can test and roll back independently.

```sh
# From the temporary Latch checkout
xcodebuild -project apps/LatchMobile/App/LatchMobile.xcodeproj -scheme LatchMobile \
  -destination "id=$SIMULATOR_UDID" CODE_SIGNING_ALLOWED=NO build

# From the temporary Overlord Mobile checkout
xcodebuild -project Overlord.xcodeproj -scheme Overlord \
  -destination "id=$SIMULATOR_UDID" CODE_SIGNING_ALLOWED=NO build
```
