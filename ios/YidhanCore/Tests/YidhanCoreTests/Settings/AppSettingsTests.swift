import Foundation
import Testing
@testable import YidhanCore

/// A `UserDefaults` of its own for one test, removed when the test ends.
final class TestDefaults {
    let name = "yidhan-tests-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: name)!
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
    }
}

@Suite("Settings") @MainActor struct AppSettingsTests {
    let userA = uuid("c0000000-0000-4000-8000-00000000000a")
    let userB = uuid("c0000000-0000-4000-8000-00000000000b")

    @Test func defaultsBeforeAnyChoice() {
        let store = TestDefaults()
        let settings = AppSettings(defaults: store.defaults)
        #expect(settings.theme == nil)
        #expect(settings.textSize == .default)
        #expect(settings.autoLock(for: userA) == .oneHour)
        #expect(settings.autoLock(for: nil) == .oneHour)
    }

    @Test func choicesLastAcrossLaunchesUnderTheWebsKeys() {
        let store = TestDefaults()
        let settings = AppSettings(defaults: store.defaults)
        settings.setTheme(.dark)
        settings.setTextSize(.large)
        settings.setAutoLock(.fifteenMinutes, for: userA)

        #expect(store.defaults.string(forKey: "yidhan-theme") == "dark")
        #expect(store.defaults.string(forKey: "yidhan:editor:text-size") == "large")
        #expect(store.defaults.string(forKey: "yidhan-c0000000-0000-4000-8000-00000000000a-vault-auto-lock-minutes") == "15")

        let relaunched = AppSettings(defaults: store.defaults)
        #expect(relaunched.theme == .dark)
        #expect(relaunched.textSize == .large)
        #expect(relaunched.autoLock(for: userA) == .fifteenMinutes)
    }

    @Test func theWebsStepsAndChoices() {
        #expect(ThemeChoice.allCases.map(\.label) == ["Light", "Dark"])
        #expect(TextSizeChoice.allCases.map(\.label) == ["Small", "Default", "Large"])
        #expect(TextSizeChoice.allCases.map(\.scale) == [0.9, 1, 1.15])
        #expect(AutoLockChoice.allCases.map(\.label) == ["Off", "15 minutes", "1 hour"])
        #expect(AutoLockChoice.allCases.map(\.duration) == [nil, .seconds(900), .seconds(3600)])
    }

    @Test func autoLockIsPerAccount() {
        let store = TestDefaults()
        let settings = AppSettings(defaults: store.defaults)
        settings.setAutoLock(.off, for: userA)
        #expect(settings.autoLock(for: userA) == .off)
        #expect(settings.autoLock(for: userB) == .oneHour)
    }

    /// A value from a newer version, or a damaged one, reads as the default. For
    /// auto-lock that is 1 hour: nothing but choosing Off turns it off.
    @Test func aStrangeStoredValueFallsBackToTheDefault() {
        let store = TestDefaults()
        let key = AppSettings.autoLockKey(for: userA)
        for stored: Any in ["30", "abc", "", "-1", " 0", "0.0", "15minutes", 0, 15, false, ["0"]] {
            store.defaults.set(stored, forKey: key)
            store.defaults.set(stored, forKey: AppSettings.themeKey)
            store.defaults.set(stored, forKey: AppSettings.textSizeKey)
            let settings = AppSettings(defaults: store.defaults)
            #expect(settings.autoLock(for: userA) == .oneHour, "\(stored)")
            #expect(settings.theme == nil, "\(stored)")
            #expect(settings.textSize == .default, "\(stored)")
        }
        for (text, choice) in [("sepia", nil), ("Dark", nil), ("light", ThemeChoice.light)] {
            store.defaults.set(text, forKey: AppSettings.themeKey)
            #expect(AppSettings(defaults: store.defaults).theme == choice)
        }
        store.defaults.set("0", forKey: key)
        #expect(AppSettings(defaults: store.defaults).autoLock(for: userA) == .off)
    }

    // MARK: Library view

    @Test func theLibraryViewIsCardsUntilChosenAndPerAccount() {
        let store = TestDefaults()
        let settings = AppSettings(defaults: store.defaults)
        #expect(settings.libraryView(for: userA) == .cards)
        #expect(settings.libraryView(for: nil) == .cards)

        settings.setLibraryView(.list, for: userA)
        #expect(settings.libraryView(for: userA) == .list)
        // Where it must not reach: another account, and signed out.
        #expect(settings.libraryView(for: userB) == .cards)
        #expect(settings.libraryView(for: nil) == .cards)

        #expect(store.defaults.string(forKey: "yidhan-c0000000-0000-4000-8000-00000000000a-library-view") == "list")
        #expect(AppSettings(defaults: store.defaults).libraryView(for: userA) == .list)
        #expect(LibraryViewChoice.allCases.map(\.label) == ["Cards", "List"])
    }

    @Test func aStrangeLibraryViewReadsAsCards() {
        let store = TestDefaults()
        let key = AppSettings.libraryViewKey(for: userA)
        for stored: Any in ["List", "grid", "", " list", 1, true, ["list"]] {
            store.defaults.set(stored, forKey: key)
            #expect(AppSettings(defaults: store.defaults).libraryView(for: userA) == .cards, "\(stored)")
        }
        // Choosing a view again replaces the strange value.
        let settings = AppSettings(defaults: store.defaults)
        settings.setLibraryView(.list, for: userA)
        #expect(settings.libraryView(for: userA) == .list)
    }

    // MARK: With the session

    @Test func changingAutoLockDoesNotLockNow() async {
        let store = TestDefaults()
        let (harness, settings) = await unlocked(store)
        settings.setAutoLock(.fifteenMinutes, for: harness.userId("migrated"))
        settings.setAutoLock(.off, for: harness.userId("migrated"))
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.keys != nil)
    }

    @Test func aShorterTimeLocksFromTheNextBackground() async {
        let store = TestDefaults()
        let (harness, settings) = await unlocked(store)
        let user = harness.userId("migrated")
        settings.setAutoLock(.fifteenMinutes, for: user)

        harness.session.didEnterBackground()
        harness.clock.advance(by: .seconds(15 * 60))
        harness.session.didBecomeActive()
        #expect(harness.session.screen == .locked)
    }

    /// The time is read when the app goes to the background; a change made while it is
    /// there applies from the next time.
    @Test func aChangeAppliesFromTheNextBackgroundNotThisOne() async {
        let store = TestDefaults()
        let (harness, settings) = await unlocked(store)
        let user = harness.userId("migrated")

        harness.session.didEnterBackground() // 1 hour, the default
        settings.setAutoLock(.fifteenMinutes, for: user)
        harness.clock.advance(by: .seconds(20 * 60))
        harness.session.didBecomeActive()
        #expect(harness.session.screen == .unlocked)

        harness.session.didEnterBackground() // now 15 minutes
        harness.clock.advance(by: .seconds(20 * 60))
        harness.session.didBecomeActive()
        #expect(harness.session.screen == .locked)
    }

    @Test func offNeverLocksOnItsOwn() async {
        let store = TestDefaults()
        let (harness, settings) = await unlocked(store)
        settings.setAutoLock(.off, for: harness.userId("migrated"))
        harness.session.didEnterBackground()
        harness.clock.advance(by: .seconds(30 * 24 * 3600))
        harness.session.didBecomeActive()
        #expect(harness.session.screen == .unlocked)
    }

    @Test func aDamagedStoredValueStillLocksAfterAnHour() async {
        let store = TestDefaults()
        let (harness, _) = await unlocked(store)
        store.defaults.set("never", forKey: AppSettings.autoLockKey(for: harness.userId("migrated")))
        harness.session.didEnterBackground()
        harness.clock.advance(by: .seconds(3600))
        harness.session.didBecomeActive()
        #expect(harness.session.screen == .locked)
    }

    /// Theme and text size are display settings. Changing them, or auto-lock, never
    /// reloads, clears or changes the library.
    @Test func changingSettingsLeavesTheLibraryAlone() async {
        let store = TestDefaults()
        let (harness, settings) = await unlocked(store)
        harness.puller.rows(harness.twoNotes("migrated"))
        await harness.session.loadLibrary()
        let before = harness.session.library.state
        let generation = harness.session.library.generation
        let pulls = harness.puller.pullCount

        settings.setTheme(.light)
        settings.setTheme(.dark)
        settings.setTextSize(.small)
        settings.setTextSize(.large)
        settings.setAutoLock(.fifteenMinutes, for: harness.userId("migrated"))

        #expect(harness.session.library.state == before)
        #expect(harness.session.library.generation == generation)
        #expect(harness.session.library.isRefreshing == false)
        #expect(harness.puller.pullCount == pulls)
        #expect(harness.session.screen == .unlocked)
    }

    /// The web keeps every one of these through sign-out (only the vault keys are
    /// cleared), so the phone does too.
    @Test func settingsLastThroughSignOutAndLock() async {
        let store = TestDefaults()
        let (harness, settings) = await unlocked(store)
        let user = harness.userId("migrated")
        settings.setTheme(.light)
        settings.setTextSize(.small)
        settings.setAutoLock(.off, for: user)

        harness.session.lock()
        await harness.session.signOut()

        let after = AppSettings(defaults: store.defaults)
        #expect(after.theme == .light)
        #expect(after.textSize == .small)
        #expect(after.autoLock(for: user) == .off)
    }

    /// Signed out there is no account, so the default applies. Signing in again picks up
    /// the account's own choice.
    @Test func signedOutUsesTheDefaultAndSignInPicksUpTheAccountsChoice() async {
        let store = TestDefaults()
        let (harness, settings) = await unlocked(store)
        let user = harness.userId("migrated")
        settings.setAutoLock(.fifteenMinutes, for: user)
        await harness.session.signOut()
        #expect(settings.autoLock(for: harness.session.user?.id) == .oneHour)

        await harness.signInAndUnlock("migrated")
        harness.session.didEnterBackground()
        harness.clock.advance(by: .seconds(15 * 60))
        harness.session.didBecomeActive()
        #expect(harness.session.screen == .locked)
    }

    @Test func versionText() {
        #expect(SettingsCopy.privacyPolicyURL.absoluteString == "https://yidhan.vercel.app/privacy")
        #expect(SettingsCopy.versionText(short: "0.1.0", build: "1") == "0.1.0 (1)")
        #expect(SettingsCopy.versionText(short: "0.1.0", build: nil) == "0.1.0")
        #expect(SettingsCopy.versionText(short: nil, build: nil) == "Unknown")
    }

    private func unlocked(_ store: TestDefaults) async -> (SessionHarness, AppSettings) {
        let harness = SessionHarness(accounts: ["migrated"])
        let settings = AppSettings(defaults: store.defaults)
        harness.session.autoLockSetting = { settings.autoLock(for: $0).duration }
        await harness.signInAndUnlock("migrated")
        return (harness, settings)
    }
}
