import Foundation

/// Decides when a calendar failure has lasted long enough to be worth a
/// full-screen warning, and remembers what the user said about it.
struct CalendarFailureTracker {
    enum Kind: String {
        /// The refresh token is dead; only signing in again will help.
        case authExpired
        /// Anything else (network, Calendar API, ...), which may clear by itself.
        case other

        init(errorMessage: String) {
            self = errorMessage.hasPrefix("invalid_grant") ? .authExpired : .other
        }
    }

    /// Both must be met, so a brief blip (e.g. no network just after waking)
    /// or a few quick "Check Now" clicks don't raise the warning.
    static let minimumDuration: TimeInterval = 5 * 60
    static let minimumFailures = 3

    /// The kind of failure the user permanently dismissed. Lasts until the
    /// calendar works again, so the next outage is reported. Dismissing a
    /// network failure doesn't hide a later expired token.
    private(set) var dismissedKind: Kind?
    private var firstFailure: Date?
    private var failureCount = 0
    private var latestKind: Kind?
    private var snoozedUntil: Date = .distantPast

    init(dismissedKind: Kind? = nil) {
        self.dismissedKind = dismissedKind
    }

    mutating func recordFailure(_ kind: Kind, at date: Date) {
        if firstFailure == nil { firstFailure = date }
        failureCount += 1
        latestKind = kind
    }

    mutating func recordSuccess() {
        self = CalendarFailureTracker()
    }

    /// Starts the persistence count over, keeping any snooze or dismissal.
    mutating func restartCount() {
        firstFailure = nil
        failureCount = 0
        latestKind = nil
    }

    mutating func snooze(until date: Date) {
        snoozedUntil = date
    }

    mutating func dismiss() {
        dismissedKind = latestKind
    }

    /// The kind of failure to warn about now, or nil if there's nothing to show.
    func kindToAlert(at date: Date) -> Kind? {
        guard let firstFailure, let latestKind,
              failureCount >= Self.minimumFailures,
              date.timeIntervalSince(firstFailure) >= Self.minimumDuration,
              date >= snoozedUntil,
              latestKind != dismissedKind else { return nil }
        return latestKind
    }
}
