import BackgroundTasks
import Foundation
import YidhanCore

/// Asks iOS to run the app once after the auto-lock time, so the key leaves memory while
/// the app is away (`AppSession.wokeForAutoLock`).
///
/// iOS suspends an app seconds after it leaves the screen, and nothing runs in it then. A
/// background refresh is the one way it offers to run again later without a server. It is
/// a request, not an alarm: iOS runs it some time after the date, or not at all with
/// Background App Refresh off, in Low Power Mode, or for an app that is rarely opened.
/// Then the key goes when the app comes back, before anything is shown, as before.
///
/// The task sends nothing and reads nothing. `Info.plist` names it and declares `fetch`.
@MainActor
final class BackgroundAutoLock: AutoLockWake {
    static let identifier = "com.yidhan.app.auto-lock"

    func schedule(after delay: Duration) {
        let request = BGAppRefreshTaskRequest(identifier: Self.identifier)
        // A second late rather than early: an early wake only asks again.
        request.earliestBeginDate = Date(timeIntervalSinceNow: TimeInterval(delay.components.seconds) + 1)
        // Throws in the simulator and with Background App Refresh off. The return to the
        // app still locks.
        try? BGTaskScheduler.shared.submit(request)
    }

    func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
    }
}
