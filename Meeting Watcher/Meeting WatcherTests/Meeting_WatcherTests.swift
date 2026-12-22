//
//  Meeting_WatcherTests.swift
//  Meeting WatcherTests
//
//  Created by Tom Manley on 7/29/26.
//

import Foundation
import Testing
@testable import Meeting_Watcher

struct Meeting_WatcherTests {

    @Test func example() async throws {
        // Write your test here and use APIs like `#expect(...)` to check expected conditions.
        // Swift Testing Documentation
        // https://developer.apple.com/documentation/testing
    }

    @Test func extractsKnoxMeetingURLWithAtSign() throws {
        let text = "Join here: https://meeting.samsung.net/@/j/12345678 See you there."
        let url = GoogleCalendarService.extractKnoxMeetingURL(from: text)
        #expect(url?.absoluteString == "https://meeting.samsung.net/@/j/12345678")
    }

    @Test func extractsZoomURLWithQueryString() throws {
        let text = "https://us02web.zoom.us/j/1234567890?pwd=abc%3D%3D+def#success"
        let url = GoogleCalendarService.extractZoomURL(from: text)
        #expect(url?.absoluteString == "https://us02web.zoom.us/j/1234567890?pwd=abc%3D%3D+def#success")
    }

    private func failingTracker(_ kind: CalendarFailureTracker.Kind, since start: Date) -> CalendarFailureTracker {
        var tracker = CalendarFailureTracker()
        for minute in 0...5 {
            tracker.recordFailure(kind, at: start.addingTimeInterval(Double(minute) * 60))
        }
        return tracker
    }

    @Test func alertsOnlyOnceFailurePersists() {
        let start = Date(timeIntervalSince1970: 0)
        var tracker = CalendarFailureTracker()
        tracker.recordFailure(.other, at: start)
        // One old failure isn't enough, and neither are several quick ones.
        #expect(tracker.kindToAlert(at: start.addingTimeInterval(3600)) == nil)
        tracker.recordFailure(.other, at: start)
        tracker.recordFailure(.other, at: start)
        #expect(tracker.kindToAlert(at: start.addingTimeInterval(299)) == nil)
        #expect(tracker.kindToAlert(at: start.addingTimeInterval(300)) == .other)
        tracker.restartCount()
        #expect(tracker.kindToAlert(at: start.addingTimeInterval(300)) == nil)
    }

    @Test func snoozedFailureAlertsAgainLater() {
        let start = Date(timeIntervalSince1970: 0)
        var tracker = failingTracker(.authExpired, since: start)
        tracker.snooze(until: start.addingTimeInterval(3600))
        #expect(tracker.kindToAlert(at: start.addingTimeInterval(3599)) == nil)
        #expect(tracker.kindToAlert(at: start.addingTimeInterval(3600)) == .authExpired)
    }

    @Test func dismissalLastsUntilRecoveryOrADifferentKind() {
        let start = Date(timeIntervalSince1970: 0)
        let later = start.addingTimeInterval(3600)
        var tracker = failingTracker(.other, since: start)
        tracker.dismiss()
        tracker.restartCount()
        for _ in 0..<3 { tracker.recordFailure(.other, at: start) }
        #expect(tracker.kindToAlert(at: later) == nil)
        tracker.recordFailure(.authExpired, at: start)
        #expect(tracker.kindToAlert(at: later) == .authExpired)
        tracker.recordSuccess()
        #expect(tracker.dismissedKind == nil)
    }

    @Test func cachedMeetingsSurviveReloadUntilTheDayIsOver() throws {
        let suite = "MeetingCacheTests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let meeting = CalendarMeeting(
            id: "1", title: "Standup", start: now, end: now.addingTimeInterval(1800),
            joinURL: URL(string: "https://zoom.us/j/1"), provider: .zoom, isDeclined: false, room: nil)

        MeetingCache(defaults: defaults).save([meeting])

        #expect(MeetingCache(defaults: defaults).load(now: now) == [meeting])
        #expect(MeetingCache(defaults: defaults).load(now: now.addingTimeInterval(2 * 86400)).isEmpty)
    }
}
