// Checks the fonts inside a built Yidhan.app against the names the code asks for.
//
//   swift ios/scripts/check-fonts.swift <path to Yidhan.app> <path to ios/Yidhan>
//
// iOS draws the system font, and says nothing, when a font the app names is not in the
// bundle or is not registered. This fails when:
// - a file in the app's `UIAppFonts` is not in the app, or does not parse as a font;
// - a font file is in the app and not in `UIAppFonts`;
// - a name in `Theme/AppFonts.swift` is not the PostScript name of a registered file;
// - a registered file has a PostScript name `AppFonts.swift` does not ask for;
// - a Swift file other than `AppFonts.swift` writes a font's name as a string, so a
//   name could drift from the file without this check seeing it;
// - a `Font.custom` call has no `relativeTo:`, so its text would not follow Dynamic Type;
// - a `Font.custom` call is outside `AppFonts.swift` and `ReadingFonts.swift`, so a font
//   could be set without the line height its family needs (`AppFont`);
// - a file that sets the writer's words (the reader, the editor, the title field, the
//   PDF) names the sans, which is for the interface only;
// - a font's licence is not in the app beside it.

import CoreText
import Foundation

var failures: [String] = []
func fail(_ message: String) { failures.append(message) }

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    print("usage: swift check-fonts.swift <Yidhan.app> <ios/Yidhan>")
    exit(2)
}
let app = URL(fileURLWithPath: arguments[1])
let sources = URL(fileURLWithPath: arguments[2])
let files = FileManager.default

// MARK: - What the app registers

guard let plistData = try? Data(contentsOf: app.appendingPathComponent("Info.plist")),
      let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
      let registered = plist["UIAppFonts"] as? [String], !registered.isEmpty
else {
    print("FAIL the app's Info.plist has no UIAppFonts")
    exit(1)
}

/// PostScript name to the file that carries it.
var bundled: [String: String] = [:]
for file in registered {
    let url = app.appendingPathComponent(file)
    guard files.fileExists(atPath: url.path) else {
        fail("UIAppFonts lists \(file), which is not in the app")
        continue
    }
    guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor], !descriptors.isEmpty else {
        fail("\(file) does not parse as a font")
        continue
    }
    for descriptor in descriptors {
        guard let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String else {
            fail("\(file) has no PostScript name")
            continue
        }
        bundled[name] = file
    }
}

let fontExtensions: Set<String> = ["ttf", "otf", "ttc"]
let inApp = ((try? files.contentsOfDirectory(atPath: app.path)) ?? []).filter { fontExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
for file in inApp where !registered.contains(file) {
    fail("\(file) is in the app and not in UIAppFonts")
}

// MARK: - What the code asks for

let appFontsFile = sources.appendingPathComponent("Theme/AppFonts.swift")
guard let appFonts = try? String(contentsOf: appFontsFile, encoding: .utf8) else {
    print("FAIL cannot read \(appFontsFile.path)")
    exit(1)
}
let nameLine = try! NSRegularExpression(pattern: #"static let \w+Name = "([^"]+)""#)
let asked = nameLine.matches(in: appFonts, range: NSRange(appFonts.startIndex..., in: appFonts)).compactMap { match in
    Range(match.range(at: 1), in: appFonts).map { String(appFonts[$0]) }
}
if asked.isEmpty { fail("found no font names in AppFonts.swift") }
for name in asked where bundled[name] == nil {
    fail("AppFonts names \(name), which no registered file carries (registered: \(bundled.keys.sorted().joined(separator: ", ")))")
}
for (name, file) in bundled.sorted(by: { $0.key < $1.key }) where !asked.contains(name) {
    fail("\(file) is registered as \(name), which AppFonts does not ask for")
}

/// The files that set the writer's words. The sans must not reach them.
let noteFiles: Set<String> = ["ReadingFonts.swift", "InlineText.swift", "NoteDocumentView.swift", "ListViews.swift",
                              "EditorStyle.swift", "NoteTitleField.swift", "ListMarkerLayout.swift", "NotePDF.swift"]
let sansMention = try! NSRegularExpression(pattern: #"\bsans\w*Name\b|AppFont\.sans\b|sansNames\b"#)
let customFontFiles: Set<String> = ["AppFonts.swift", "ReadingFonts.swift"]

// A name written anywhere else is one this check cannot hold to the file.
let literalFont = try! NSRegularExpression(pattern: #"(UIFont\(name:|\.custom\()\s*""#)
if let walker = files.enumerator(at: sources, includingPropertiesForKeys: nil) {
    for case let url as URL in walker where url.pathExtension == "swift" {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            let range = NSRange(line.startIndex..., in: line)
            let namesAFace = bundled.keys.contains { line.contains("\"\($0)\"") }
            if line.contains(".custom("), !line.trimmingCharacters(in: .whitespaces).hasPrefix("//"), !line.contains("relativeTo:") {
                fail("\(url.lastPathComponent):\(index + 1) sets a custom font with no relativeTo:, so it ignores Dynamic Type")
            }
            if url.lastPathComponent != "AppFonts.swift", literalFont.firstMatch(in: line, range: range) != nil || namesAFace {
                fail("\(url.lastPathComponent):\(index + 1) writes a font name as a string; use AppFonts")
            }
            let code = !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
            if code, line.contains(".custom("), !customFontFiles.contains(url.lastPathComponent) {
                fail("\(url.lastPathComponent):\(index + 1) sets a custom font itself; use an AppFont, which carries its line height")
            }
            if code, noteFiles.contains(url.lastPathComponent), sansMention.firstMatch(in: line, range: range) != nil {
                fail("\(url.lastPathComponent):\(index + 1) sets the sans on the writer's words")
            }
        }
    }
}

// MARK: - Licences

let licences = ["Piazzolla": "piazzolla-OFL.txt", "Commissioner": "commissioner-OFL.txt", "CourierPrime": "courier-prime-OFL.txt"]
for name in bundled.keys.sorted() {
    guard let licence = licences.first(where: { name.hasPrefix($0.key) })?.value else {
        fail("\(name) has no licence listed in check-fonts.swift")
        continue
    }
    if !files.fileExists(atPath: app.appendingPathComponent(licence).path) {
        fail("\(licence), the licence for \(name), is not in the app")
    }
}

// MARK: - Result

if failures.isEmpty {
    print("PASS \(bundled.count) fonts registered, in the app, and named in AppFonts: \(bundled.keys.sorted().joined(separator: ", "))")
} else {
    for failure in Array(Set(failures)).sorted() { print("FAIL \(failure)") }
    exit(1)
}
