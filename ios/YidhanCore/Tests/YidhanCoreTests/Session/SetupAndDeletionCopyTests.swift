import Foundation
import Testing
@testable import YidhanCore

// 169-5: the words for setup and deletion, and the rule that no new file logs or stores
// a secret. The flows themselves are tested through the recording client in
// YidhanSupabaseTests (SetupWriteTests, DeletionRecordingTests).

@Suite("Setup and deletion copy")
struct SetupAndDeletionCopyTests {
    @Test func aFailedSaveAfterTheWriteNeverSaysNothingChanged() {
        #expect(SetupCopy.text(for: AuthGatewayError.network, writeSent: false) == SetupCopy.offline)
        #expect(SetupCopy.text(for: AuthGatewayError.network, writeSent: true) == SetupCopy.notSavedYet)
        #expect(SetupCopy.text(for: VaultProcedureError.notPersisted, writeSent: false) == SetupCopy.notSavedYet)
        #expect(SetupCopy.text(for: AuthGatewayError.server(message: "fake detail"), writeSent: false) == SetupCopy.failed)
        #expect(SetupCopy.text(for: AuthGatewayError.server(message: "fake detail"), writeSent: true) == SetupCopy.notSavedYet)
    }

    @Test func daysLeftReadAsOnTheWeb() {
        #expect(DeletionCopy.deletedIn(days: 0) == "Deleted today, unless you choose Stay.")
        #expect(DeletionCopy.deletedIn(days: 1) == "Deleted in 1 day, unless you choose Stay.")
        #expect(DeletionCopy.deletedIn(days: 14) == "Deleted in 14 days, unless you choose Stay.")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let status = { (seconds: TimeInterval) in AccountDeletionStatus(state: .pending, releaseAt: now.addingTimeInterval(seconds), cancelledAt: nil) }
        // Rounded up, never below zero (`Math.ceil`, `Math.max(0, …)`).
        #expect(status(1).daysRemaining(now: now) == 1)
        #expect(status(86_400).daysRemaining(now: now) == 1)
        #expect(status(86_401).daysRemaining(now: now) == 2)
        #expect(status(-5).daysRemaining(now: now) == 0)
    }

    @Test func theDateReadsDayMonthYear() {
        let date = Date(timeIntervalSince1970: 1_798_452_000) // 28 December 2026, 10:00 UTC
        let text = DeletionCopy.date(date, locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "UTC")!)
        #expect(text == "28 December 2026")
        #expect(DeletionCopy.farewell(date: text) == "Your account will be deleted on 28 December 2026. Sign in before then to cancel.")
        #expect(abs(DeletionCopy.releaseDate(from: date).timeIntervalSince(date) - 14 * 86_400) < 1)
    }

    @Test func eachFailureHasItsOwnLineAndNoneEchoesTheServer() {
        #expect(DeletionCopy.text(for: AccountDeletionError.verificationFailed) == DeletionCopy.wrongSecret)
        #expect(DeletionCopy.text(for: AccountDeletionError.confirmationRefused) == DeletionCopy.confirmationRefused)
        #expect(DeletionCopy.text(for: AccountDeletionError.alreadyProcessing) == DeletionCopy.alreadyProcessing)
        #expect(DeletionCopy.text(for: AccountDeletionError.codeNotSent) == DeletionCopy.codeNotSent)
        #expect(DeletionCopy.text(for: AuthGatewayError.network) == DeletionCopy.offline)
        #expect(DeletionCopy.text(for: AuthGatewayError.server(message: "fake detail")) == DeletionCopy.generic)
    }

    @Test func theKitTextCarriesTheKeyAndTheWebsInstructions() {
        let text = SetupCopy.kitText(recoveryKey: "FAKE-KEY")
        #expect(text.contains("FAKE-KEY"))
        #expect(text.contains("Use your recovery key"))
    }

    /// No file added or changed for setup and deletion logs, prints, or writes to
    /// defaults, files or the pasteboard. The one pasteboard use is the setup screen's
    /// Copy, on this device only and for two minutes, checked in the app target's file.
    @Test func theNewFilesNeitherLogNorStore() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let core = [
            "Sources/YidhanCore/Session/AccountDeletion.swift",
            "Sources/YidhanCore/Session/AccountDeletionModel.swift",
            "Sources/YidhanCore/Session/AppSession.swift",
            "Sources/YidhanCore/Session/RecoveryKitModel.swift",
            "Sources/YidhanCore/Session/SetupWordCheck.swift",
            "Sources/YidhanSupabase/SupabaseAccountDeletion.swift",
            "Sources/YidhanSupabase/SupabaseMetadataStore.swift",
            "Sources/YidhanCore/Vault/PassphraseSuggestion.swift",
            "Sources/YidhanCore/Store/StarterNotes.swift",
            "Sources/YidhanStore/StarterNoteSeeding.swift",
        ]
        let forbidden = ["print(", "NSLog", "os_log", "Logger(", "debugPrint", "dump(", "UserDefaults", "UIPasteboard", "FileManager", ".write(to"]
        for path in core {
            let text = try String(contentsOf: root.appending(path: path), encoding: .utf8)
            for word in forbidden {
                #expect(!text.contains(word), "\(path) uses \(word)")
            }
        }
        let app = root.deletingLastPathComponent()
        for path in ["Yidhan/Session/SetupScreens.swift", "Yidhan/Session/RecoveryKitScreens.swift", "Yidhan/Settings/DeletionViews.swift"] {
            let text = try String(contentsOf: app.appending(path: path), encoding: .utf8)
            for word in forbidden where word != "UIPasteboard" {
                #expect(!text.contains(word), "\(path) uses \(word)")
            }
        }
        let setup = try String(contentsOf: app.appending(path: "Yidhan/Session/SetupScreens.swift"), encoding: .utf8)
        #expect(setup.components(separatedBy: "UIPasteboard.general").count == 2)
        // Both Copy buttons, the recovery key's and the suggested passphrase's, go through it.
        #expect(setup.components(separatedBy: "copyOnThisDeviceOnly(").count == 4)
        #expect(setup.contains(".localOnly: true"))
        // The suggested passphrase has no text selection: the system's Copy from that menu
        // writes to the general pasteboard with no expiry, around the helper.
        let suggested = try #require(setup.range(of: "@ViewBuilder private var suggested"))
        let buttons = try #require(setup.range(of: "@ViewBuilder private var suggestionButtons"))
        #expect(!setup[suggested.upperBound..<buttons.lowerBound].contains(".textSelection"))
        #expect(setup.contains(".expirationDate"))
        #expect(!(try String(contentsOf: app.appending(path: "Yidhan/Settings/DeletionViews.swift"), encoding: .utf8)).contains("UIPasteboard"))
    }
}

/// The banner's timing rule (`DeletionBanner` calls it): a cancelled wait, or a wait for
/// a banner that was replaced, hides nothing.
@MainActor
@Suite("Deletion banner")
struct DeletionBannerTests {
    @Test func theBannerHidesItselfAfterTheWait() async {
        let model = AccountDeletionModel.forGallery(banner: "Welcome home")
        await model.expireBanner("Welcome home", after: .milliseconds(1))
        #expect(model.banner == nil)
    }

    @Test func aCancelledWaitHidesNothing() async {
        let model = AccountDeletionModel.forGallery(banner: "Welcome home")
        let wait = Task { await model.expireBanner("Welcome home", after: .seconds(60)) }
        wait.cancel()
        await wait.value
        #expect(model.banner == "Welcome home")
    }

    @Test func theWaitForAnOldBannerLeavesTheNewOne() async {
        let model = AccountDeletionModel.forGallery(banner: "Your account will be deleted on 28 December 2026. Sign in before then to cancel.")
        await model.expireBanner("Welcome home", after: .milliseconds(1))
        #expect(model.banner?.hasPrefix("Your account will be deleted") == true)
    }
}

