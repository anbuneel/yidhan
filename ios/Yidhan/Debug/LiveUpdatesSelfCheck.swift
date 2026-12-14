#if DEBUG
import Foundation
@testable import YidhanCore
@testable import YidhanStore

/// The live-updates fallback in the app, against the in-memory server: a subscribe that
/// fails, the flag, the timed pull, the retry. No socket, no request.
enum LiveUpdatesSelfCheck {
    /// A pull every second and retries within a second, so the check runs in seconds.
    static let shortTimers = LiveUpdatesPolicy(pullInterval: .seconds(1), subscribeFirstRetry: .milliseconds(300), subscribeMaxRetry: .seconds(1))
}

extension SyncSelfCheck {
    /// The subscribe is refused, so the flag goes up. Another device writes a note; the
    /// timed pull brings it in with no realtime event. The socket comes back; the retry
    /// subscribes and the flag goes down.
    func liveUpdatesFallback(_ lab: SyncLab) async throws -> String? {
        lab.realtime.failsSubscribe = true
        let (session, _) = try await open(lab)
        await SyncLab.until { session.liveUpdatesOff }
        try expect(session.liveUpdatesOff, "the flag was not set after a failed subscribe")
        try expect(!session.engine.isRealtimeActive, "realtime is running")
        let pullsBefore = session.timedPullRuns

        let id = UUID().uuidString.lowercased()
        _ = try lab.server.otherDeviceSaves(id, title: "Fake missed title", html: "<p>Fake missed words</p>", keys: lab.keys)
        guard let noteId = LowercaseUUID(id) else { throw Failure(description: "no id") }
        await SyncLab.eventually { session.storedNote(noteId) != nil }
        try expect(session.storedNote(noteId) != nil, "the timed pull did not bring the note in")
        try expect(session.timedPullRuns > pullsBefore, "no timed pull ran")
        try expect(session.liveUpdatesOff, "the flag cleared while the subscribe still fails")
        let attemptsWhileDown = lab.realtime.attemptCount

        lab.realtime.failsSubscribe = false
        await SyncLab.eventually { !session.liveUpdatesOff }
        try expect(!session.liveUpdatesOff, "the flag did not clear")
        try expect(session.engine.isRealtimeActive && lab.realtime.isOpen, "realtime is not running")
        try expect(lab.realtime.subscribeCount == 1, "subscribed \(lab.realtime.subscribeCount) times")
        return "timed pulls \(session.timedPullRuns), subscribe attempts while down \(attemptsWhileDown), retries \(session.subscribeRetries)"
    }
}
#endif

#if DEBUG
import UIKit

/// `-AutoPull` with a `pull-*` gallery state: once the screen is up, finds the pull-to-
/// refresh control SwiftUI made and pulls it twice, half a second apart, as a finger
/// would: the control starts refreshing, the list moves down, and its action is sent.
/// No touch reaches the screen; this runs the same refresh action a finger runs. The
/// console says how many controls the screen has and when each pull is sent.
@MainActor
enum AutoPull {
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-AutoPull") }

    static func run() async {
        try? await Task.sleep(for: .seconds(1.5))
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        let controls = windows.flatMap { scrollViews(in: $0) }.compactMap { view in view.refreshControl.map { (view, $0) } }
        galleryLog("SYNC-GALLERY refresh controls=\(controls.count)")
        // A sheet's views come after the screen under it.
        guard let (scroll, control) = controls.last else { return }
        for pull in 1...2 {
            control.beginRefreshing()
            scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top - control.frame.height), animated: true)
            control.sendActions(for: .valueChanged)
            galleryLog("SYNC-GALLERY synthetic pull \(pull)")
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        let own = (view as? UIScrollView).map { [$0] } ?? []
        return own + view.subviews.flatMap { scrollViews(in: $0) }
    }
}
#endif

#if DEBUG
/// A gallery line, sent at once: a launch with `--stdout` buffers otherwise.
func galleryLog(_ line: String) {
    print(line)
    fflush(stdout)
}
#endif
