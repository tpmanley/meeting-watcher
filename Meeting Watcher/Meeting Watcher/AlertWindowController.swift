import AppKit
import SwiftUI
import os

private let logger = Logger(subsystem: "com.tommanley.meetingwatcher", category: "AlertWindowController")

/// What the user did on the overlay. The controller only reports it;
/// `AppDelegate` owns the resulting dismissed/snoozed state and re-evaluates.
enum AlertAction {
    case join(CalendarMeeting)
    case snooze(CalendarMeeting)
    case dismiss(CalendarMeeting)
    case dismissAll
    /// Escape: snoozes everything shown rather than silently dismissing it,
    /// since it's easy to hit by accident while the overlay grabs focus.
    case escape
}

/// Plain `NSWindow` defaults `canBecomeKey`/`canBecomeMain` to `false` for a
/// borderless style mask, which can leave the overlay unable to take key
/// status if something else (a system dialog, another high-level overlay)
/// is contending for focus when it appears — the buttons stop responding to
/// clicks and there's no keyboard escape hatch. Overriding both plus adding
/// an Escape handler here makes the overlay always interactable.
final class AlertOverlayWindow: NSWindow {
    var onEscape: (() -> Void)?

    static func makeForAllScreens() -> [AlertOverlayWindow] {
        NSScreen.screens.map { screen in
            let window = AlertOverlayWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = NSColor.black.withAlphaComponent(0.85)
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            return window
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onEscape?()
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Shows a full-screen, always-on-top overlay on every connected display
/// when there's one or more active meetings you haven't joined. Dismissed by
/// clicking "Join" on one of them (which also opens its join link), "Dismiss
/// All", or Escape — any of those resolves the whole batch shown, not just
/// the meeting that was clicked. As a failsafe against the overlay ever
/// getting stuck unresponsive, the whole batch also auto-hides after
/// `watchdogInterval` — but that path does *not* run `onResolved`, since the
/// meeting was never actually acknowledged: `evaluateState` (still active,
/// still not in `dismissedMeetingIDs`) will just show it again on its next
/// poll.
final class AlertWindowController {
    private var windows: [AlertOverlayWindow] = []
    private var pulseTimer: Timer?
    private var watchdogTimer: Timer?
    private let watchdogInterval: TimeInterval = 15 * 60
    private var currentMeetingIDs: Set<String> = []
    /// Joins clicked during the pre-start grace window, deferred until the
    /// meeting's start time. Kept separate from the overlay's lifetime —
    /// clicking Join still dismisses the overlay right away, the link just
    /// opens later. Keyed by meeting ID so a second click doesn't double-open.
    private var pendingJoinTimers: [String: Timer] = [:]

    func show(meetings: [CalendarMeeting], onAction: @escaping (AlertAction) -> Void) {
        guard !meetings.isEmpty else { return }

        // evaluateState calls this every ~20s with the full current
        // alerting set. Re-binding to an identical set would just flicker
        // the overlay for no reason, so only skip when nothing changed —
        // don't skip outright just because a window is already up, or a
        // meeting that goes active mid-alert (and its resolve closure) gets
        // silently dropped.
        let newIDs = Set(meetings.map(\.id))
        guard windows.isEmpty || newIDs != currentMeetingIDs else { return }
        currentMeetingIDs = newIDs

        if windows.isEmpty {
            windows = AlertOverlayWindow.makeForAllScreens()
            NSApp.activate(ignoringOtherApps: true)
        }

        for window in windows {
            window.onEscape = { onAction(.escape) }
            window.contentView = NSHostingView(rootView: AlertContentView(
                meetings: meetings,
                onJoin: { [weak self] meeting in
                    self?.join(meeting)
                    onAction(.join(meeting))
                },
                onSnooze: { onAction(.snooze($0)) },
                onDismiss: { onAction(.dismiss($0)) },
                onDismissAll: { onAction(.dismissAll) }
            ))
            window.makeKeyAndOrderFront(nil)
        }

        watchdogTimer?.invalidate()
        let watchdogInterval = self.watchdogInterval
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: watchdogInterval, repeats: false) { [weak self] _ in
            logger.error("watchdog: alert for \(meetings.map(\.title), privacy: .public) still up after \(watchdogInterval)s, force-hiding (not marking as resolved) so it can re-alert")
            self?.dismiss()
        }
    }

    /// Opens the meeting's join link now if it has already started, otherwise
    /// schedules it to open at the start time (the overlay goes up a minute
    /// early, and joining early just leaves you sitting in a waiting room).
    private func join(_ meeting: CalendarMeeting) {
        guard let joinURL = meeting.joinURL else { return }
        let delay = meeting.start.timeIntervalSinceNow
        guard delay > 0 else {
            logger.notice("join '\(meeting.title, privacy: .public)': opening now")
            NSWorkspace.shared.open(joinURL)
            return
        }
        logger.notice("join '\(meeting.title, privacy: .public)': deferring \(Int(delay))s until start")
        pendingJoinTimers[meeting.id]?.invalidate()
        let timer = Timer(fire: meeting.start, interval: 0, repeats: false) { [weak self] _ in
            logger.notice("join '\(meeting.title, privacy: .public)': start time reached, opening")
            NSWorkspace.shared.open(joinURL)
            self?.pendingJoinTimers[meeting.id] = nil
        }
        // .common so it still fires on time while the status-bar menu is open.
        RunLoop.main.add(timer, forMode: .common)
        pendingJoinTimers[meeting.id] = timer
    }

    func dismiss() {
        watchdogTimer?.invalidate()
        watchdogTimer = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        currentMeetingIDs = []
    }

    var isShowing: Bool { !windows.isEmpty }
}

enum FailureAlertAction {
    case fix
    case remindLater
    case dismiss
}

/// The full-screen warning for a calendar failure that hasn't cleared.
final class FailureAlertController {
    private var windows: [AlertOverlayWindow] = []
    private var shown: (CalendarFailureTracker.Kind, String)?
    /// Same failsafe as the meeting overlay: don't stay up forever if it gets
    /// stuck unresponsive. The next poll shows it again.
    private var watchdogTimer: Timer?

    func show(kind: CalendarFailureTracker.Kind, errorMessage: String,
              onAction: @escaping (FailureAlertAction) -> Void) {
        // Called every ~20s; only rebuild when the content changes.
        if let shown, shown == (kind, errorMessage) { return }
        shown = (kind, errorMessage)

        if windows.isEmpty {
            logger.notice("showing calendar failure alert: \(errorMessage, privacy: .public)")
            windows = AlertOverlayWindow.makeForAllScreens()
            NSApp.activate(ignoringOtherApps: true)
        }
        for window in windows {
            // Easy to hit by accident, so never a permanent dismissal.
            window.onEscape = { onAction(.remindLater) }
            window.contentView = NSHostingView(rootView: FailureAlertView(
                kind: kind,
                errorMessage: errorMessage,
                onFix: { onAction(.fix) },
                onRemindLater: { onAction(.remindLater) },
                onDismiss: { onAction(.dismiss) }
            ))
            window.makeKeyAndOrderFront(nil)
        }

        watchdogTimer?.invalidate()
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: false) { [weak self] _ in
            logger.error("watchdog: force-hiding calendar failure alert")
            self?.dismiss()
        }
    }

    func dismiss() {
        watchdogTimer?.invalidate()
        watchdogTimer = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        shown = nil
    }
}
