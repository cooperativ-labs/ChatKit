# Paused reading drift baseline

The Gallery replays fixture snapshots through the existing `ChatConversation`. The base revision is `e9ebb48`. The opt-in replay exercises the existing transcript, follow policy and host boundaries.

## Replay the fixture

Run `ReadingDriftUITests/testFixtureMatrix` in the `ChatKitGallery` scheme on a booted iOS simulator. The tests use a real drag and require the Jump to latest control to confirm that tail follow released before measurement. Each test checks evidence capture. Drift can exceed the proposed 2 pt gate in a successful baseline test.

```sh
xcodebuild -project Gallery/ChatKitGallery.xcodeproj -scheme ChatKitGallery \
  -destination "id=$SIMULATOR_UDID" -parallel-testing-enabled NO \
  -only-testing:ChatKitGalleryUITests/ReadingDriftUITests/testFixtureMatrix test
```

For an individual manual run, launch the Gallery with `-readingDrift` followed by a scenario below. Drag toward older history until Jump to latest appears, then tap **Measure**. Use `-driftProse` for the marked source character in wrapping prose, `-driftActivity` for the group headed by operation `tool-1`, and `-driftCustomFont` for the Gallery's Georgia and Courier configuration. Relaunch before each run.

| Scenario | Fixture update |
| --- | --- |
| `local` | Insert 25 older turns in the lazy history and publish the old first prompt as the prepend hint. |
| `fetched` | Apply that page after a 250 ms host delay. |
| `repeatedHint` | Apply the delayed page with the same hint already present on initial render. |
| `regroup` | Split a two-operation activity group directly above the prose into two rows. |
| `preview` | Stage a footer attachment chip, then supply its encoded thumbnail after 250 ms. |
| `footer` | Replace the composer with request controls for 550 ms and restore the composer. |
| `reflow` | Narrow the conversation column to 72% of window width. |
| `streaming` | Publish 100 growing and shrinking tail snapshots on a nominal 50 ms schedule. |
| `concurrent` | Publish the same stream and insert one 25-turn history page at update 20. |

The fixture has 100 numbered history turns with mixed heights, a stable prose character, a 180-line fence and a live tail. The probe seeds the target to 32 pt below the visible top before recording, with a 1 pt setup tolerance. The probe reads the UIKit text view's selection rectangle for the fixture's marked character and converts it to window coordinates without changing selection. For activity, an opt-in diagnostic view marks the requested group’s rendered bounds and the probe converts those UIKit bounds to the window. It derives the viewport from the enclosing vertical scroll view's bounds and adjusted insets, clipped to the window safe area. It reads geometry on display callbacks and takes a separate settled sample at least 550 ms after the final fixture event. The probe's viewport write is confined to setup.

The application writes `Documents/reading-drift-<scenario>-<target>-<font>.json` in its data container. Copy the files before rerunning a case on the same device.

```sh
container=$(xcrun simctl get_app_container "$SIMULATOR_UDID" dev.cooperativ.chatkit.gallery data)
ls "$container"/Documents/reading-drift-*.json
```

Each report records fixture event times and generations, sampled window rectangles, target presence, vertical visibility, requested font configuration, actual rendered face and size for text targets, Dynamic Type setting and legal scroll offsets. Peak is the largest absolute observed change in the target’s distance from the visible top. Settled is the signed displacement in the explicit settled sample, positive downward. Clamp residual is the signed distance from the ideal offset to its nearest legal edge. Missing text geometry leaves drift unavailable for that sample. The report separately logs display callbacks that lacked a viewport.

## Measured results

Measured on December 15, 2026 using Xcode 27.2 and iOS 27.2 (24B8117). Both simulators used the Large Dynamic Type setting. Code, prose and the grouped header all started 32 pt below the visible top. The fixtures ran once per matrix combination. The custom-font combinations cover local prepend and prose reflow.

A dash means the metric was unavailable. A lower bound in the peak column means some display callbacks had no target geometry. Offscreen targets with usable geometry still have numeric drift. The clamp column shows the settled residual, where zero means the 32 pt guide was reachable within the measured scroll range. Rows with sparse samples provide less evidence about intermediate motion.

### iPhone 18 Pro

| Case | Target and rendered font | Peak (pt) | Settled (pt) | Settled target | Clamp (pt) | Display samples / missing | Settled after event (ms) |
| --- | --- | ---: | ---: | --- | ---: | ---: | ---: |
| Local prepend | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | 805.7 | +573.3 | Visible | 0 | 4 / 0 | 737 |
| Delayed fetch | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | ≥0 | — | Missing geometry | — | 14 / 11 | 577 |
| Delayed fetch, reused hint | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | ≥0 | — | Missing geometry | — | 21 / 18 | 584 |
| Split anchored group | Group `tool-1` | 0 | 0 | Visible | 0 | 35 / 0 | 564 |
| Split group above prose | `PROSE_ANCHOR`, .SFUI-Regular 17 pt | 34.3 | +34.3 | Visible | 0 | 38 / 0 | 552 |
| Delayed footer thumbnail | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | 0 | 0 | Visible | 0 | 7 / 0 | 665 |
| Request footer and restore | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | 0 | 0 | Visible | 0 | 10 / 0 | 706 |
| Narrow column | `PROSE_ANCHOR`, .SFUI-Regular 17 pt | 198.0 | +198.0 | Visible | 0 | 30 / 0 | 578 |
| Tail streaming | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | 0 | 0 | Visible | 0 | 36 / 0 | 588 |
| Prepend during streaming | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | 1375.0 | -1023.0 | Offscreen | 0 | 33 / 0 | 644 |
| Local prepend | `LINE_087`, Courier 13 pt | — | — | Missing geometry | — | 18 / 17 | 585 |
| Narrow column | `PROSE_ANCHOR`, Georgia 17 pt | 192.0 | +192.0 | Visible | 0 | 34 / 0 | 583 |

### iPad (A16)

| Case | Target and rendered font | Peak (pt) | Settled (pt) | Settled target | Clamp (pt) | Display samples / missing | Settled after event (ms) |
| --- | --- | ---: | ---: | --- | ---: | ---: | ---: |
| Local prepend | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | — | — | Missing geometry | — | 2 / 1 | 587 |
| Delayed fetch | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | ≥0 | — | Missing geometry | — | 10 / 7 | 736 |
| Delayed fetch, reused hint | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | 0 | 0 | Visible | 0 | 6 / 0 | 604 |
| Split anchored group | Group `tool-1` | 0 | 0 | Visible | 0 | 37 / 0 | 587 |
| Split group above prose | `PROSE_ANCHOR`, .SFUI-Regular 17 pt | 34.5 | +34.5 | Visible | 0 | 37 / 0 | 587 |
| Delayed footer thumbnail | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | 0 | 0 | Visible | 0 | 6 / 0 | 554 |
| Request footer and restore | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | 0 | 0 | Visible | 0 | 10 / 0 | 678 |
| Narrow column | `PROSE_ANCHOR`, .SFUI-Regular 17 pt | 110.0 | +110.0 | Visible | 0 | 37 / 0 | 569 |
| Tail streaming | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | 0 | 0 | Visible | 0 | 38 / 0 | 677 |
| Prepend during streaming | `LINE_087`, .AppleSystemUIFontMonospaced-Regular 13 pt | ≥0 | — | Missing geometry | — | 121 / 113 | 586 |
| Local prepend | `LINE_087`, Courier 13 pt | — | — | Missing geometry | — | 14 / 13 | 576 |
| Narrow column | `PROSE_ANCHOR`, Georgia 17 pt | 75.5 | +75.5 | Visible | 0 | 31 / 0 | 567 |

## Findings

- Adding history was the least stable operation. The iPhone moved line 87 by 573.3 pt after a local prepend and by 1,023 pt upward during concurrent streaming. The delayed fetch left the marker unmaterialized at the settled sample on both devices, even though its message ID remained in the fixture. The repeated-hint case lost the marker on iPhone and held the guide on iPad. A separate iPhone Courier run measured 2,237.3 pt of settled drift after a local prepend, while the serial run lost the marker.
- Splitting the group held the surviving group header at the guide, while the same change moved the prose marker below it by about 34 pt on both devices. Column reflow moved the same source character by 198 and 192 pt on iPhone, and by 110 and 75.5 pt on iPad, with system and custom fonts respectively.
- The attachment and request cases changed the available viewport height and left line 87 at the guide in the observed samples. Tail-only streaming also held the guide on both devices. The measured settled offsets reported zero clamp residual where target geometry was available.

Both Gallery matrix tests and seven existing macOS activity and tail-follow tests passed. The two matrix tests captured 24 reports. The installed simulator runtime was iOS 27.2. iOS 17 and physical devices were unavailable. The Gallery replay uses a delayed composer thumbnail because its Markdown renderer drops image references. The width case exercises reflow through a controlled column resize. Runtime coverage is limited to this fixture, simulated devices, Large Dynamic Type and the listed font combinations. Rotation, native split view, interactive keyboard gestures, accessibility modes, host app integration and ten-repeat acceptance runs remain for the later validation objectives.
