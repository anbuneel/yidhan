import Foundation
import Testing
@testable import YidhanCore

// Auto-lock drops the key when the time is up, not when the app comes back. The Kotlin
// twin is `lockWhenDue` in `AppSession.kt`. The first half says where it must not fire.

@MainActor
private final class FakeWake: AutoLockWake {
    private(set) var asked: [Duration] = []
    private(set) var cancels = 0
    func schedule(after delay: Duration) { asked.append(delay) }
    func cancel() { cancels += 1 }
}

/// Holds `waitForAutoLock` until the test opens it.
private final class HeldWait: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [CheckedContinuation<Void, Never>] = []
    private var asked: [Duration] = []

    var durations: [Duration] { lock.withLock { asked } }

    func wait(_ duration: Duration) async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                asked.append(duration)
                waits.append(continuation)
            }
        }
    }

    func openAll() {
        let held = lock.withLock {
            defer { waits = [] }
            return waits
        }
        held.forEach { $0.resume() }
    }
}

@MainActor
private func settle(until done: () -> Bool = { false }) async {
    for _ in 0..<200 where !done() { await Task.yield() }
}

@MainActor
@Suite("Auto-lock in the background", .serialized)
struct AutoLockInBackgroundTests {
    // MARK: Where it must not fire

    @Test func inFrontAndBeforeTheTimeNothingLocks() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        let session = harness.session
        await harness.signInAndUnlock("migrated")
        harness.clock.advance(by: .seconds(36_000))
        // In front: a late wake from an earlier trip does nothing.
        #expect(session.lockWhenDue() == nil)
        #expect(session.screen == .unlocked)

        #expect(session.didEnterBackground() == .seconds(3600))
        harness.clock.advance(by: .seconds(3599))
        #expect(session.lockWhenDue() == .seconds(1))
        #expect(session.screen == .unlocked)
        // A second signal in one trip counts from the first.
        #expect(session.didEnterBackground() == .seconds(1))
        session.didBecomeActive()
        #expect(session.screen == .unlocked)
        #expect(session.keyHolder.keys?.isWiped == false)
    }

    @Test func autoLockOffAsksForNoWakeAndLocksNothing() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let session = harness.session
        let wake = FakeWake()
        session.autoLockWake = wake
        session.autoLockSetting = { _ in nil }
        await harness.signInAndUnlock("migrated")
        session.sceneDidChange(to: .background)
        harness.clock.advance(by: .seconds(3_600_000))
        session.wokeForAutoLock()
        #expect(wake.asked.isEmpty)
        #expect(session.screen == .unlocked)
    }

    @Test func withNoKeyNothingIsAskedForAndNoScreenChanges() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let session = harness.session
        await session.start()
        #expect(session.didEnterBackground() == nil)
        harness.clock.advance(by: .seconds(36_000))
        #expect(session.lockWhenDue() == nil)
        #expect(session.screen == .signIn)
        session.didBecomeActive()

        await harness.signIn("migrated")
        await session.unlock(passphrase: harness.account("migrated").wrongPassphrase)
        let notice = session.unlockNoticeText
        #expect(session.didEnterBackground() == nil)
        harness.clock.advance(by: .seconds(36_000))
        #expect(session.lockWhenDue() == nil)
        session.didBecomeActive()
        #expect(session.unlockNoticeText == notice)
    }

    /// Back and unlocked again: the old trip's timer and wake must not lock the new key.
    @Test func anOldTripNeverLocksANewUnlock() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let session = harness.session
        let held = HeldWait()
        session.waitForAutoLock = { await held.wait($0) }
        await harness.signInAndUnlock("migrated")
        session.didEnterBackground()
        await settle { !held.durations.isEmpty }
        harness.clock.advance(by: .seconds(3600))
        session.didBecomeActive()
        #expect(session.screen == .locked)
        await session.unlock(passphrase: harness.account("migrated").rightPassphrase)

        // Away again, a moment ago. The first trip's timer ends now.
        session.waitForAutoLock = { _ in try await Task.sleep(for: .seconds(3600)) }
        session.didEnterBackground()
        held.openAll()
        await settle()
        session.wokeForAutoLock()
        #expect(session.screen == .unlocked)
        #expect(session.keyHolder.keys?.isWiped == false)
        session.didBecomeActive()
    }

    // MARK: Where it must

    @Test func theKeyGoesWhenTheTimeIsUpAndTheAppHasNotComeBack() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        let session = harness.session
        await harness.signInAndUnlock("migrated")
        let key = try #require(session.keyHolder.keys)
        session.didEnterBackground()
        harness.clock.advance(by: .seconds(3600))
        #expect(session.lockWhenDue() == nil)
        #expect(session.screen == .locked)
        #expect(session.keyHolder.isEmpty)
        #expect(key.isWiped)
        session.didBecomeActive()
        #expect(session.screen == .locked)
    }

    @Test func theTimerLocksWhileTheAppStillRuns() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        let session = harness.session
        let held = HeldWait()
        session.waitForAutoLock = { await held.wait($0) }
        await harness.signInAndUnlock("migrated")
        let key = try #require(session.keyHolder.keys)
        session.didEnterBackground()
        await settle { !held.durations.isEmpty }
        #expect(held.durations == [.seconds(3600)])
        #expect(session.screen == .unlocked)
        harness.clock.advance(by: .seconds(3600))
        held.openAll()
        await settle { session.screen == .locked }
        #expect(session.screen == .locked)
        #expect(key.isWiped)
    }

    @Test func iosIsAskedForAWakeAndAnEarlyOneAsksAgain() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let session = harness.session
        let wake = FakeWake()
        session.autoLockWake = wake
        session.autoLockSetting = { _ in .seconds(900) }
        await harness.signInAndUnlock("migrated")
        session.sceneDidChange(to: .background)
        #expect(wake.asked == [.seconds(900)])
        harness.clock.advance(by: .seconds(600))
        session.wokeForAutoLock()
        #expect(session.screen == .unlocked)
        #expect(wake.asked == [.seconds(900), .seconds(300)])
        harness.clock.advance(by: .seconds(300))
        session.wokeForAutoLock()
        #expect(session.screen == .locked)
        #expect(wake.asked.count == 2)
        // Back in front: nothing waits any more.
        session.sceneDidChange(to: .active)
        #expect(wake.cancels == 1)
    }

    @Test func anUnlockStillRunningIsDropped() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signIn("migrated")
        let gate = Gate()
        harness.gateway.gateAfterRead = gate
        let session = harness.session
        let passphrase = harness.account("migrated").rightPassphrase
        let unlocking = Task { await session.unlock(passphrase: passphrase) }
        await gate.untilArrived()
        #expect(session.didEnterBackground() == .seconds(3600))
        harness.clock.advance(by: .seconds(3600))
        session.lockWhenDue()
        await gate.open()
        await unlocking.value
        #expect(session.keyHolder.isEmpty)
        #expect(session.screen == .locked)
        #expect(!session.isWorking)
    }

    /// Words on an open note are saved with the key, before it goes. `NoteSyncHostTests`
    /// covers the store side of the same observer.
    @Test func whatWatchesTheKeyRunsWhileItStillOpensAndOnlyOnce() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        let session = harness.session
        await harness.signInAndUnlock("migrated")
        let key = try #require(session.keyHolder.keys)
        var sawOpenKey: [Bool] = []
        let watching = session.keyHolder.observeWillClear { sawOpenKey.append(!key.isWiped) }
        session.didEnterBackground()
        harness.clock.advance(by: .seconds(3600))
        session.lockWhenDue()
        session.didBecomeActive()
        #expect(sawOpenKey == [true])
        watching.cancel()
    }

    /// The phone may itself be locked, and then it may not say what Face ID can do. The
    /// offer is made when the app is back, and Face ID starts by itself as before.
    @Test func faceIDIsAskedAboutOnlyWhenTheAppIsBack() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        let session = harness.session
        await harness.enrol("migrated")
        session.didEnterBackground()
        harness.base.clock.advance(by: .seconds(3600))
        harness.keychain.availabilityValue = .notAvailable
        session.lockWhenDue()
        #expect(session.screen == .locked)
        #expect(session.biometricOffer == nil)
        #expect(harness.keychain.itemCount == 1)

        harness.keychain.availabilityValue = .available(.faceID)
        session.didBecomeActive()
        #expect(session.biometricOffer == .faceID)
        await session.autoUnlockWithBiometricsIfDue()
        #expect(session.screen == .unlocked)
    }
}
