import Foundation

/// Expiration and lifetime calculation for preferences (§4.4.4, §4.5.2).
public enum PreferenceLifetime {
    /// Computes the exact expiration timestamp for a given preference scope.
    /// - Parameters:
    ///   - scope: Target lifetime scope.
    ///   - referenceDate: Anchor date (defaults to current time).
    ///   - calendar: Calendar used for date component calculation.
    /// - Returns: Expiration Date, or nil if no fixed time limit applies.
    public static func computeExpiration(
        scope: PreferenceScope,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> Date? {
        switch scope {
        case .thisTrip:
            // Dynamic lifetime: invalidated at session arrival or termination
            nil
        case .today:
            // End of local day: 23:59:59
            calendar.date(bySettingHour: 23, minute: 59, second: 59, of: referenceDate)
        case .untilChanged:
            // Persistent until overwritten
            nil
        }
    }

    /// Determines whether a preference has expired against the given date.
    /// - Parameters:
    ///   - preference: The preference to check.
    ///   - currentDate: Current evaluation timestamp.
    /// - Returns: True if expired and subject to deletion.
    public static func isExpired(
        preference: Preference,
        currentDate: Date = .now
    ) -> Bool {
        guard let expiresAt = preference.expiresAt else { return false }
        return currentDate > expiresAt
    }
}
