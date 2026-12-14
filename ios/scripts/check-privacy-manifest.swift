// Checks the privacy manifest inside a built Yidhan.app (plan item 105).
//
//   swift ios/scripts/check-privacy-manifest.swift <path to Yidhan.app> [<source PrivacyInfo.xcprivacy>]
//
// Fails when:
// - the app has no PrivacyInfo.xcprivacy at its root, or it does not parse;
// - it differs from the source file, when one is given;
// - a key, an API category, a reason code, a data type or a purpose is not one Xcode
//   knows (a misspelling), or a required key is missing;
// - the app's code links a required-reason API whose category the manifest does not
//   declare, unless it is listed in `knownUndeclared` below;
// - the manifest declares a category the app's code does not link.
//
// The allowed keys, categories, reason codes, data types and purposes are copied from
// Xcode 27.2's own property list editor definitions
// (Xcode.app/Contents/PlugIns/DVTCorePlistStructDefs.dvtplugin, "App Privacy
// Configuration"). Which symbols belong to which category is from Apple's
// required-reason API list; to confirm against Apple's current page. The doc that
// traces each entry to code is docs/setup/ios-app-store.md.

import Foundation

// MARK: - What Xcode accepts

let topLevelKeys: Set<String> = [
    "NSPrivacyTracking", "NSPrivacyTrackingDomains", "NSPrivacyAccessedAPITypes", "NSPrivacyCollectedDataTypes",
]

let reasonsByCategory: [String: Set<String>] = [
    "NSPrivacyAccessedAPICategoryFileTimestamp": ["0A2A.1", "3B52.1", "C617.1", "DDA9.1"],
    "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1", "3D61.1", "8FFB.1"],
    "NSPrivacyAccessedAPICategoryDiskSpace": ["7D9E.1", "85F4.1", "B728.1", "E174.1"],
    "NSPrivacyAccessedAPICategoryActiveKeyboards": ["3EC4.1", "54BD.1"],
    "NSPrivacyAccessedAPICategoryUserDefaults": ["1C8F.1", "AC6B.1", "C56D.1", "CA92.1"],
]

let dataTypes: Set<String> = [
    "AdvertisingData", "AudioData", "BrowsingHistory", "CoarseLocation", "Contacts", "CrashData", "CreditInfo",
    "CustomerSupport", "DeviceID", "EmailAddress", "EmailsOrTextMessages", "EnvironmentScanning", "Fitness",
    "GameplayContent", "Hands", "Head", "Health", "Name", "OtherDataTypes", "OtherDiagnosticData",
    "OtherFinancialInfo", "OtherUsageData", "OtherUserContactInfo", "OtherUserContent", "PaymentInfo",
    "PerformanceData", "PhoneNumber", "PhotosorVideos", "PhysicalAddress", "PreciseLocation",
    "ProductInteraction", "PurchaseHistory", "SearchHistory", "SensitiveInfo", "UserID",
].reduce(into: []) { $0.insert("NSPrivacyCollectedDataType" + $1) }

let purposes: Set<String> = [
    "Analytics", "AppFunctionality", "DeveloperAdvertising", "Other", "ProductPersonalization",
    "ThirdPartyAdvertising",
].reduce(into: []) { $0.insert("NSPrivacyCollectedDataTypePurpose" + $1) }

// MARK: - Which linked symbols need which category

/// Imported C and Foundation symbols, without the leading underscore and any `$` suffix.
let symbolCategories: [String: String] = [
    "stat": "FileTimestamp", "stat64": "FileTimestamp", "fstat": "FileTimestamp", "fstat64": "FileTimestamp",
    "fstatat": "FileTimestamp", "lstat": "FileTimestamp", "lstat64": "FileTimestamp",
    "getattrlist": "FileTimestamp", "fgetattrlist": "FileTimestamp", "getattrlistat": "FileTimestamp",
    "getattrlistbulk": "FileTimestamp",
    "NSFileCreationDate": "FileTimestamp", "NSFileModificationDate": "FileTimestamp",
    "NSURLCreationDateKey": "FileTimestamp", "NSURLContentModificationDateKey": "FileTimestamp",
    "NSURLContentAccessDateKey": "FileTimestamp", "NSURLAttributeModificationDateKey": "FileTimestamp",
    "mach_absolute_time": "SystemBootTime",
    "statfs": "DiskSpace", "statfs64": "DiskSpace", "fstatfs": "DiskSpace", "fstatfs64": "DiskSpace",
    "statvfs": "DiskSpace", "fstatvfs": "DiskSpace",
    "NSFileSystemFreeSize": "DiskSpace", "NSFileSystemSize": "DiskSpace",
    "NSURLVolumeAvailableCapacityKey": "DiskSpace", "NSURLVolumeAvailableCapacityForImportantUsageKey": "DiskSpace",
    "NSURLVolumeAvailableCapacityForOpportunisticUsageKey": "DiskSpace", "NSURLVolumeTotalCapacityKey": "DiskSpace",
    "OBJC_CLASS_$_NSUserDefaults": "UserDefaults",
]

/// Objective-C selectors the code sends.
let selectorCategories: [String: String] = [
    "systemUptime": "SystemBootTime",
    "activeInputModes": "ActiveKeyboards",
    "fileModificationDate": "FileTimestamp",
    "fileCreationDate": "FileTimestamp",
    "standardUserDefaults": "UserDefaults",
]

/// Linked, not declared, and left for the owner. Each needs a line in
/// docs/setup/ios-app-store.md, "Open points". Remove an entry once it is declared.
let knownUndeclared: [String: String] = [
    // libsodium's randombytes (Clibsodium.xcframework, swift-sodium) calls fstat on
    // /dev/urandom to check it is a character device. No reason code Xcode offers fits.
    "fstat": "libsodium randombytes, open point 1",
]

// MARK: - Checks

var failures: [String] = []
func fail(_ message: String) { failures.append(message) }

let arguments = CommandLine.arguments.dropFirst()
guard let appPath = arguments.first else {
    print("usage: swift check-privacy-manifest.swift <Yidhan.app> [<source PrivacyInfo.xcprivacy>]")
    exit(2)
}
let app = URL(fileURLWithPath: appPath)
let manifestURL = app.appendingPathComponent("PrivacyInfo.xcprivacy")

guard let manifestData = FileManager.default.contents(atPath: manifestURL.path) else {
    print("FAIL: no PrivacyInfo.xcprivacy in \(app.path)")
    exit(1)
}
guard let manifest = try? PropertyListSerialization.propertyList(from: manifestData, format: nil) as? [String: Any] else {
    print("FAIL: \(manifestURL.path) does not parse as a dictionary property list")
    exit(1)
}

if let sourcePath = arguments.dropFirst().first {
    if FileManager.default.contents(atPath: sourcePath) != manifestData {
        fail("the built manifest differs from \(sourcePath)")
    }
}

for key in manifest.keys where !topLevelKeys.contains(key) { fail("unknown top-level key \(key)") }
for key in topLevelKeys where manifest[key] == nil { fail("missing top-level key \(key)") }
if manifest["NSPrivacyTracking"] != nil, !(manifest["NSPrivacyTracking"] is Bool) { fail("NSPrivacyTracking is not a Boolean") }
if let domains = manifest["NSPrivacyTrackingDomains"], !(domains is [String]) { fail("NSPrivacyTrackingDomains is not an array of strings") }

var declared: Set<String> = []
if let entries = manifest["NSPrivacyAccessedAPITypes"] {
    if let entries = entries as? [[String: Any]] {
        for (index, entry) in entries.enumerated() {
            for key in entry.keys where key != "NSPrivacyAccessedAPIType" && key != "NSPrivacyAccessedAPITypeReasons" {
                fail("accessed API \(index): unknown key \(key)")
            }
            guard let category = entry["NSPrivacyAccessedAPIType"] as? String else {
                fail("accessed API \(index): no NSPrivacyAccessedAPIType")
                continue
            }
            guard let allowed = reasonsByCategory[category] else {
                fail("accessed API \(index): unknown category \(category)")
                continue
            }
            if declared.contains(category) { fail("\(category) is declared twice") }
            declared.insert(category)
            guard let reasons = entry["NSPrivacyAccessedAPITypeReasons"] as? [String], !reasons.isEmpty else {
                fail("\(category): NSPrivacyAccessedAPITypeReasons is missing or empty")
                continue
            }
            for reason in reasons where !allowed.contains(reason) { fail("\(category): reason \(reason) is not one of \(allowed.sorted())") }
        }
    } else {
        fail("NSPrivacyAccessedAPITypes is not an array of dictionaries")
    }
}

let collectedKeys: Set<String> = [
    "NSPrivacyCollectedDataType", "NSPrivacyCollectedDataTypeLinked", "NSPrivacyCollectedDataTypeTracking",
    "NSPrivacyCollectedDataTypePurposes",
]
if let entries = manifest["NSPrivacyCollectedDataTypes"] {
    if let entries = entries as? [[String: Any]] {
        for (index, entry) in entries.enumerated() {
            for key in entry.keys where !collectedKeys.contains(key) { fail("collected data \(index): unknown key \(key)") }
            for key in collectedKeys where entry[key] == nil { fail("collected data \(index): missing \(key)") }
            if let type = entry["NSPrivacyCollectedDataType"] as? String, !dataTypes.contains(type) {
                fail("collected data \(index): unknown type \(type)")
            }
            for key in ["NSPrivacyCollectedDataTypeLinked", "NSPrivacyCollectedDataTypeTracking"] where entry[key] != nil && !(entry[key] is Bool) {
                fail("collected data \(index): \(key) is not a Boolean")
            }
            if let list = entry["NSPrivacyCollectedDataTypePurposes"] {
                if let list = list as? [String], !list.isEmpty {
                    for purpose in list where !purposes.contains(purpose) { fail("collected data \(index): unknown purpose \(purpose)") }
                } else {
                    fail("collected data \(index): NSPrivacyCollectedDataTypePurposes is not a non-empty array of strings")
                }
            }
        }
    } else {
        fail("NSPrivacyCollectedDataTypes is not an array of dictionaries")
    }
}

// MARK: - The code in the app

func run(_ arguments: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// The executable, and any dylib beside it or in Frameworks (a Debug build puts the
/// code in Yidhan.debug.dylib).
var binaries: [URL] = []
if let info = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")),
   let executable = info["CFBundleExecutable"] as? String {
    binaries.append(app.appendingPathComponent(executable))
}
for folder in [app, app.appendingPathComponent("Frameworks")] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    for name in names where name.hasSuffix(".dylib") { binaries.append(folder.appendingPathComponent(name)) }
}
if binaries.isEmpty { fail("no executable found in \(app.path)") }

/// Category -> what in the code needs it.
var linked: [String: Set<String>] = [:]
for binary in binaries {
    for line in run(["nm", "-u", binary.path]).split(separator: "\n") {
        var symbol = line.trimmingCharacters(in: .whitespaces)
        guard symbol.hasPrefix("_") else { continue }
        symbol.removeFirst()
        if !symbol.hasPrefix("OBJC_CLASS_$_"), let dollar = symbol.firstIndex(of: "$") { symbol = String(symbol[..<dollar]) }
        if let category = symbolCategories[symbol] { linked["NSPrivacyAccessedAPICategory" + category, default: []].insert(symbol) }
    }
    for line in run(["otool", "-v", "-s", "__TEXT", "__objc_methname", binary.path]).split(separator: "\n") {
        guard let name = line.split(separator: " ", maxSplits: 1).last.map({ $0.trimmingCharacters(in: .whitespaces) }) else { continue }
        if let category = selectorCategories[name] { linked["NSPrivacyAccessedAPICategory" + category, default: []].insert(name) }
    }
}

for (category, uses) in linked.sorted(by: { $0.key < $1.key }) where !declared.contains(category) {
    let unexplained = uses.filter { knownUndeclared[$0] == nil }
    if unexplained.isEmpty {
        for use in uses.sorted() { print("note: \(use) needs \(category), not declared: \(knownUndeclared[use]!)") }
    } else {
        fail("the code links \(unexplained.sorted().joined(separator: ", ")), which needs \(category); declare it or explain it in knownUndeclared")
    }
}
for category in declared.sorted() where linked[category] == nil {
    fail("the manifest declares \(category), but no linked code uses it")
}

// MARK: - Result

print("manifest: \(manifestURL.path)")
print("declared: \(declared.sorted().joined(separator: ", "))")
for (category, uses) in linked.sorted(by: { $0.key < $1.key }) {
    print("linked: \(category) <- \(uses.sorted().joined(separator: ", "))")
}
if failures.isEmpty {
    print("OK: the privacy manifest is in the app, parses, and matches the code")
} else {
    for failure in failures { print("FAIL: \(failure)") }
    exit(1)
}
