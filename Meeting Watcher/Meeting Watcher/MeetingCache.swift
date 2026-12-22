import Foundation

/// Keeps the last successfully fetched meetings on disk, so they still alert
/// if the app restarts while the calendar can't be reached.
struct MeetingCache {
    private static let key = "cachedMeetings"
    var defaults: UserDefaults = .standard

    func save(_ meetings: [CalendarMeeting]) {
        defaults.set(try? JSONEncoder().encode(meetings), forKey: Self.key)
    }

    /// The saved meetings that haven't already finished before today.
    func load(now: Date = Date()) -> [CalendarMeeting] {
        guard let data = defaults.data(forKey: Self.key),
              let meetings = try? JSONDecoder().decode([CalendarMeeting].self, from: data) else { return [] }
        let startOfDay = Calendar.current.startOfDay(for: now)
        return meetings.filter { $0.end > startOfDay }
    }
}
