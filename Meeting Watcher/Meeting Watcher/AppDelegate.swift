import AppKit
import ServiceManagement
import Sparkle
import os

private let logger = Logger(subsystem: "com.tommanley.meetingwatcher", category: "AppDelegate")

@main
class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var launchAtLoginItem: NSMenuItem!
    private let calendarService = GoogleCalendarService()
    private let alertController = AlertWindowController()
    private let updaterController = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    private var pollTimer: Timer?

    private let meetingCache = MeetingCache()
    private var todaysMeetings: [CalendarMeeting] = []
    private var lastCalendarFetch: Date = .distantPast
    private var currentlyAlertingMeetingIDs: Set<String> = []
    private var dismissedMeetingIDs: Set<String> = []
    /// If a Zoom call ends within this long after a stood-down meeting's
    /// start, assume it was the previous meeting overrunning.
    private static let overrunGrace: TimeInterval = 5 * 60
    /// Meetings the user asked to be reminded about; alert again once the date passes.
    private var snoozedUntil: [String: Date] = [:]
    private static let snoozeDuration: TimeInterval = 2 * 60
    private var attendedMeetingIDs: Set<String> = []
    private var lastRenderedPastMeetingIDs: Set<String> = []
    private var calendarErrorMessage: String?
    private var isFetchingCalendar = false
    private let failureAlertController = FailureAlertController()
    private static let dismissedFailureKey = "dismissedCalendarFailure"
    private var failureTracker = CalendarFailureTracker(
        dismissedKind: UserDefaults.standard.string(forKey: AppDelegate.dismissedFailureKey)
            .flatMap(CalendarFailureTracker.Kind.init(rawValue:)))
    private static let failureSnoozeDuration: TimeInterval = 60 * 60
    /// Quiet period after "Reconnect"/"Try Again", so a cancelled sign-in or
    /// failed retry brings the warning back soon.
    private static let failureFixDuration: TimeInterval = 5 * 60

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // no Dock icon, menu bar only
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        todaysMeetings = meetingCache.load()
        setupStatusItem()
        // Failures from before or during sleep don't count: the network often
        // takes a moment to come back after waking.
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        startPolling()
    }

    private static let meetingTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    private static let appVersionString: String = {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        return "Meeting Watcher \(shortVersion)"
    }()

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        rebuildMenu()
    }

    private func updateStatusIcon() {
        if calendarErrorMessage != nil {
            let image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Meeting Watcher — calendar error")
            statusItem.button?.image = image
            statusItem.button?.contentTintColor = .systemOrange
        } else {
            statusItem.button?.image = NSImage(systemSymbolName: "video.circle", accessibilityDescription: "Meeting Watcher")
            statusItem.button?.contentTintColor = nil
        }
    }

    private func rebuildMenu() {
        updateStatusIcon()
        let menu = NSMenu()
        // `invalid_grant` means the refresh token is dead, so only signing in
        // again will help. It's still in the Keychain (`isSignedIn` stays
        // true), so without this the menu would also claim to be connected.
        if let calendarErrorMessage, CalendarFailureTracker.Kind(errorMessage: calendarErrorMessage) == .authExpired {
            let disconnectedItem = menu.addItem(withTitle: "⚠️ Disconnected from Google Calendar (token expired)",
                                                action: #selector(connectCalendar), keyEquivalent: "")
            disconnectedItem.toolTip = "Click to reconnect"
        } else {
            menu.addItem(withTitle: calendarService.isSignedIn ? "Connected to Google Calendar" : "Connect Google Calendar",
                         action: #selector(connectCalendar), keyEquivalent: "")

            if let calendarErrorMessage {
                menu.addItem(withTitle: "⚠️ Calendar error", action: nil, keyEquivalent: "").isEnabled = false
                let detailItem = menu.addItem(withTitle: "  \(calendarErrorMessage)", action: #selector(manualCheck), keyEquivalent: "")
                detailItem.toolTip = calendarErrorMessage
            }
        }
        menu.addItem(.separator())

        menu.addItem(withTitle: "Today's Meetings", action: nil, keyEquivalent: "").isEnabled = false
        if !calendarService.isSignedIn {
            menu.addItem(withTitle: "  Not signed in", action: nil, keyEquivalent: "").isEnabled = false
        } else if todaysMeetings.isEmpty {
            menu.addItem(withTitle: "  None found", action: nil, keyEquivalent: "").isEnabled = false
        } else {
            let now = Date()
            for meeting in todaysMeetings {
                let hasEnded = meeting.end <= now
                let start = Self.meetingTimeFormatter.string(from: meeting.start)
                let end = Self.meetingTimeFormatter.string(from: meeting.end)
                var title = "  \(start)–\(end)  \(meeting.title)"
                if currentlyAlertingMeetingIDs.contains(meeting.id) {
                    title += " (alerting)"
                } else if dismissedMeetingIDs.contains(meeting.id) {
                    title += " (dismissed)"
                } else if let until = snoozedUntil[meeting.id], until > now {
                    title += " (snoozed)"
                } else if meeting.isDeclined {
                    title += " (declined)"
                } else if hasEnded {
                    title += " (ended)"
                }
                let item: NSMenuItem
                if let joinURL = meeting.joinURL {
                    item = menu.addItem(withTitle: title, action: #selector(openMeetingJoinLink(_:)), keyEquivalent: "")
                    item.representedObject = joinURL
                    item.target = self
                } else {
                    item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
                    item.isEnabled = false
                }
                if meeting.isDeclined || hasEnded {
                    let attributedTitle = NSMutableAttributedString(string: title)
                    attributedTitle.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                                                  range: NSRange(location: 0, length: attributedTitle.length))
                    item.attributedTitle = attributedTitle
                }
            }
        }
        if lastCalendarFetch != .distantPast {
            let lastFetchTitle = "  Last checked: \(Self.meetingTimeFormatter.string(from: lastCalendarFetch))"
            menu.addItem(withTitle: lastFetchTitle, action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())

        menu.addItem(withTitle: "Check Now", action: #selector(manualCheck), keyEquivalent: "r")
        menu.addItem(.separator())
        launchAtLoginItem = menu.addItem(withTitle: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        let checkForUpdatesItem = menu.addItem(withTitle: "Check for Updates…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
        checkForUpdatesItem.target = updaterController
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q")
        menu.addItem(.separator())
        menu.addItem(withTitle: Self.appVersionString, action: nil, keyEquivalent: "").isEnabled = false
        statusItem.menu = menu
    }

    @objc private func openMeetingJoinLink(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func connectCalendar() {
        calendarService.signIn { [weak self] result in
            switch result {
            case .success:
                self?.rebuildMenu()
                self?.fetchCalendar()
            case .failure(let error):
                logger.error("Sign-in failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    @objc private func manualCheck() {
        fetchCalendar()
        evaluateState()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            logger.error("Failed to toggle launch at login: \(String(describing: error), privacy: .public)")
        }
        launchAtLoginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func startPolling() {
        // Refresh calendar data every 5 minutes (every minute while the last
        // fetch failed, so the error icon clears soon after the connection
        // recovers); check meeting/call state every 20s.
        fetchCalendar()

        pollTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            guard let self else { return }
            let refreshInterval: TimeInterval = self.calendarErrorMessage != nil ? 60 : 300
            if Date().timeIntervalSince(self.lastCalendarFetch) > refreshInterval {
                self.fetchCalendar()
            }
            self.evaluateState()
        }
    }

    private func fetchCalendar() {
        guard calendarService.isSignedIn else {
            logger.notice("fetchCalendar skipped: not signed in")
            return
        }
        // Guards against the error-state 60s retry overlapping a still-in-flight
        // request (whose completion could otherwise land after, and overwrite the
        // result of, a subsequent fetch).
        guard !isFetchingCalendar else {
            logger.notice("fetchCalendar skipped: already in flight")
            return
        }
        isFetchingCalendar = true
        lastCalendarFetch = Date()
        calendarService.fetchTodaysMeetings { [weak self] result in
            self?.isFetchingCalendar = false
            switch result {
            case .success(let meetings):
                logger.notice("fetchCalendar: \(meetings.count) meeting(s) today: \(meetings.map { "\($0.title) [\($0.start)–\($0.end)]" }, privacy: .public)")
                self?.todaysMeetings = meetings
                self?.meetingCache.save(meetings)
                self?.calendarErrorMessage = nil
                self?.failureTracker.recordSuccess()
                self?.saveDismissedFailure()
            case .failure(let error):
                let message = error.localizedDescription
                logger.error("Calendar fetch failed: \(message, privacy: .public)")
                self?.calendarErrorMessage = message
                self?.failureTracker.recordFailure(.init(errorMessage: message), at: Date())
            }
            self?.rebuildMenu()
            self?.updateFailureAlert()
        }
    }

    private func evaluateState() {
        evaluateMeetings()
        updateFailureAlert()
    }

    private func evaluateMeetings() {
        let now = Date()

        // Cross out meetings in the menu as soon as their end time passes,
        // rather than waiting for the next calendar re-fetch (up to 5
        // minutes away) to happen to rebuild the menu for some other reason.
        let pastMeetingIDs = Set(todaysMeetings.filter { $0.end <= now }.map(\.id))
        if pastMeetingIDs != lastRenderedPastMeetingIDs {
            lastRenderedPastMeetingIDs = pastMeetingIDs
            rebuildMenu()
        }

        let activeMeetings = todaysMeetings.filter { $0.isActive(at: now) && !$0.isDeclined }
        guard !activeMeetings.isEmpty else {
            logger.notice("evaluateState: no active meeting among \(self.todaysMeetings.count) cached (now=\(now))")
            dismissAlert()
            return
        }

        // Can't tell *which* call you're in, just that some Zoom call is
        // active — so being in a call stands down every concurrent Zoom
        // meeting, but not a concurrent meeting from a provider with no
        // join-state detection (e.g. Knox Meeting), which always alerts
        // until dismissed.
        let inZoomCall = ZoomProcessMonitor.isInMeeting()
        var toAlert: [CalendarMeeting] = []
        for meeting in activeMeetings {
            guard !dismissedMeetingIDs.contains(meeting.id) else { continue }
            if let until = snoozedUntil[meeting.id] {
                if until > now { continue }
                snoozedUntil[meeting.id] = nil
                logger.notice("snooze expired for '\(meeting.title, privacy: .public)', alerting again")
            }
            guard meeting.provider.canDetectJoinState else {
                toAlert.append(meeting)
                continue
            }
            if inZoomCall {
                // Remember that we stood this one down because a Zoom call
                // was active, so leaving that call early doesn't cause a
                // re-alert below — the call ending isn't "never joined."
                attendedMeetingIDs.insert(meeting.id)
            } else if attendedMeetingIDs.remove(meeting.id) != nil {
                if now.timeIntervalSince(meeting.start) < Self.overrunGrace {
                    // The call ended right after this meeting started, so it
                    // was almost certainly the previous meeting running over,
                    // not this one — we never joined it. Alert.
                    logger.notice("evaluateState: call ended \(Int(now.timeIntervalSince(meeting.start)))s after '\(meeting.title, privacy: .public)' started; treating as previous meeting's overrun, alerting")
                    toAlert.append(meeting)
                } else {
                    // Was in a Zoom call for this meeting and the call just
                    // ended (e.g. left early) — treat it as already handled
                    // rather than prompting to join a meeting we just left.
                    dismissedMeetingIDs.insert(meeting.id)
                }
            } else {
                toAlert.append(meeting)
            }
        }
        logger.notice("evaluateState: \(activeMeetings.count) active meeting(s) \(activeMeetings.map(\.title), privacy: .public), \(toAlert.count) to alert, inZoomCall=\(inZoomCall)")

        guard !toAlert.isEmpty else {
            dismissAlert()
            return
        }

        // Alert on the whole batch together (re-showing is harmless if
        // already showing — show() only rebinds when the set changes).
        // Each meeting is resolved individually via handleAlertAction; the
        // overlay closes once none are left to alert on.
        let newIDs = Set(toAlert.map(\.id))
        let wasAlertingSameSet = currentlyAlertingMeetingIDs == newIDs
        currentlyAlertingMeetingIDs = newIDs
        alertController.show(meetings: toAlert) { [weak self] action in
            self?.handleAlertAction(action)
        }
        if !wasAlertingSameSet { rebuildMenu() }
    }

    private func handleAlertAction(_ action: AlertAction) {
        let shown = currentlyAlertingMeetingIDs
        let snoozeDate = Date().addingTimeInterval(Self.snoozeDuration)
        switch action {
        case .join(let meeting):
            logger.notice("alert action: join '\(meeting.title, privacy: .public)'")
            dismissedMeetingIDs.insert(meeting.id)
        case .snooze(let meeting):
            logger.notice("alert action: snooze '\(meeting.title, privacy: .public)' for \(Int(Self.snoozeDuration))s")
            snoozedUntil[meeting.id] = snoozeDate
        case .dismiss(let meeting):
            logger.notice("alert action: dismiss '\(meeting.title, privacy: .public)'")
            dismissedMeetingIDs.insert(meeting.id)
        case .dismissAll:
            logger.notice("alert action: dismiss all \(shown.count) shown")
            dismissedMeetingIDs.formUnion(shown)
        case .escape:
            logger.notice("alert action: escape, snoozing all \(shown.count) shown for \(Int(Self.snoozeDuration))s")
            for id in shown { snoozedUntil[id] = snoozeDate }
        }
        rebuildMenu()
        evaluateState()
    }

    /// Shows or hides the persistent-failure warning. A meeting alert takes
    /// priority; the warning comes back once it's gone.
    private func updateFailureAlert() {
        guard currentlyAlertingMeetingIDs.isEmpty,
              let message = calendarErrorMessage,
              let kind = failureTracker.kindToAlert(at: Date()) else {
            failureAlertController.dismiss()
            return
        }
        failureAlertController.show(kind: kind, errorMessage: message) { [weak self] action in
            self?.handleFailureAction(action, kind: kind)
        }
    }

    private func handleFailureAction(_ action: FailureAlertAction, kind: CalendarFailureTracker.Kind) {
        logger.notice("failure alert action: \(String(describing: action), privacy: .public)")
        switch action {
        case .fix:
            failureTracker.snooze(until: Date().addingTimeInterval(Self.failureFixDuration))
        case .remindLater:
            failureTracker.snooze(until: Date().addingTimeInterval(Self.failureSnoozeDuration))
        case .dismiss:
            failureTracker.dismiss()
            saveDismissedFailure()
        }
        // Hide first: the overlay would otherwise cover the sign-in window.
        updateFailureAlert()
        if action == .fix {
            if kind == .authExpired {
                connectCalendar()
            } else {
                fetchCalendar()
            }
        }
    }

    private func saveDismissedFailure() {
        UserDefaults.standard.set(failureTracker.dismissedKind?.rawValue, forKey: Self.dismissedFailureKey)
    }

    @objc private func didWake() {
        logger.notice("didWake: restarting calendar failure count")
        failureTracker.restartCount()
        updateFailureAlert()
    }

    private func dismissAlert() {
        let wasAlerting = !currentlyAlertingMeetingIDs.isEmpty
        alertController.dismiss()
        currentlyAlertingMeetingIDs = []
        if wasAlerting { rebuildMenu() }
    }
}
