import Foundation

/// Expiration and lifetime calculation for preferences (§4.4.4, §4.5.2).
extension PreferenceScope {
    /// Computes the exact expiration timestamp for this preference scope.
    /// - Parameters:
    ///   - referenceDate: Anchor date (defaults to current time).
    ///   - calendar: Calendar used for date component calculation.
    /// - Returns: Expiration Date, or nil if no fixed time limit applies.
    public func expiration(from referenceDate: Date = .now, calendar: Calendar = .current) -> Date? {
        switch self {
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
}

extension Preference {
    /// Determines whether this preference has expired against the given date.
    /// - Parameters:
    ///   - currentDate: Current evaluation timestamp.
    /// - Returns: True if expired and subject to deletion.
    public func isExpired(at currentDate: Date = .now) -> Bool {
        guard let expiresAt else { return false }
        return currentDate > expiresAt
    }
}
