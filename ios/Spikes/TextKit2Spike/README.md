# TextKit 2 spike (plan item 167, session 167-1)

Throwaway code. It answers one question: can a TextKit 2 `UITextView`, wrapped for
SwiftUI, edit the v1 subset (paragraphs, empty paragraphs, `<br>`, headings 1 to 3,
bullet and ordered lists with one paragraph per item, bold, italic) well enough to build
the editor on, and on which minimum iOS. The result is in `RESULTS.md` and in the
draft PR that added this folder.

Nothing here ships. The `Yidhan` app does not reference this folder, and CI does not
build it. To remove the spike, delete `ios/Spikes/`.

## Layout

| Path | What it is |
|---|---|
| `SpikeModel/` | Swift package: a tiny v1 model, a strict stored-form parser, a serializer, the attribute bridge, the samples. `swift test` runs on macOS |
| `TextKit2Spike.xcodeproj` | Host app, hosted unit tests and UI tests. Minimum iOS 17.0 |
| `App/` | `SpikeEditor.swift` (the text view and list editing), `Styling.swift`, `SpikeApp.swift` |
| `Tests/` | Hosted XCTest cases that drive a real, focused text view |
| `UITests/` | XCUITest cases that type through the software keyboard |
| `screenshots/` | Simulator screenshots per runtime, light and dark |

Theme colours come from `ios/Yidhan/Theme/` by file reference, not a copy.

## Run

```bash
cd ios/Spikes/TextKit2Spike/SpikeModel && swift test
```

```bash
xcodebuild test -project ios/Spikes/TextKit2Spike/TextKit2Spike.xcodeproj -scheme TextKit2Spike -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO
```

Lines starting `OBSERVED` in the test log are recorded behaviour, not assertions.

Launch arguments for manual runs: `-sample <id>` (any id in `Samples.swift`, or `demo`,
`long`), `-caret <n>`, `-smartPunctuation off`.
