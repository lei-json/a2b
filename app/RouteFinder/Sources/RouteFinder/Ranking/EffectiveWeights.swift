import Foundation

/// Effective weights and candidate filter settings computed for a route search session (§4.8.11).
public struct EffectiveWeights: Equatable, Sendable {
    /// Multiplier for outdoor exposure in the scoring equation.
    public let outdoorWeight: Double

    /// Penalty in felt seconds per floor change.
    public let floorWeightSeconds: Double

    /// Penalty in felt seconds per floor traversed via stairs.
    public let stairWeightSeconds: Double

    /// Penalty in felt seconds applied to bus candidates (Stretch Goal 1).
    public let busPenaltySeconds: Double

    /// Candidate filter: if .none, drops alternative routes with outdoor time > 0.
    public let outdoorFilter: OutdoorTolerance?

    /// Candidate filter: drops alternatives taking more than this many seconds slower than the fastest.
    public let maxExtraSeconds: Double?

    /// When true, only the baseline route is returned (no alternative searches).
    public let baselineOnly: Bool

    /// When true, prevents bad weather from generating alternative routes.
    public let suppressesWeatherTrigger: Bool

    public init(
        outdoorWeight: Double,
        floorWeightSeconds: Double,
        stairWeightSeconds: Double,
        busPenaltySeconds: Double,
        outdoorFilter: OutdoorTolerance?,
        maxExtraSeconds: Double?,
        baselineOnly: Bool,
        suppressesWeatherTrigger: Bool
    ) {
        self.outdoorWeight = outdoorWeight
        self.floorWeightSeconds = floorWeightSeconds
        self.stairWeightSeconds = stairWeightSeconds
        self.busPenaltySeconds = busPenaltySeconds
        self.outdoorFilter = outdoorFilter
        self.maxExtraSeconds = maxExtraSeconds
        self.baselineOnly = baselineOnly
        self.suppressesWeatherTrigger = suppressesWeatherTrigger
    }
}
