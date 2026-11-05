import Foundation

/// Pure functional scoring and dominance evaluation for candidate routes (§4.8.11, RANK-3, RANK-4).
public enum RouteScorer {
    /// Computes the score in "felt seconds" according to the published formula (§4.8.11).
    /// Lower score is better.
    ///
    /// Score = walking time
    ///       + (outdoor time × outdoor weight × (1 + 2 × weather discomfort))
    ///       + (floor changes × floor weight)
    ///       + (stair floors × stair weight)
    ///       + bus penalty (if bus candidate)
    ///
    /// - Parameters:
    ///   - candidate: Route candidate being evaluated.
    ///   - weights: Effective weights from RANK-1.
    ///   - weather: Optional weather context. If nil or unavailable, discomfort is 0.0.
    /// - Returns: Score in felt seconds.
    public static func calculateScore(
        candidate: RouteCandidate,
        weights: EffectiveWeights,
        weather: WeatherContext? = nil
    ) -> Double {
        guard candidate.isValid else { return Double.infinity }

        // Discomfort is 0 when weather is missing, stale, or unavailable (§4.7.1, §4.8.11)
        let rawDiscomfort = weather?.status == .fresh ? (weather?.discomfort ?? 0.0) : 0.0
        let effectiveDiscomfort = rawDiscomfort.isFinite ? max(0.0, min(1.0, rawDiscomfort)) : 0.0

        let outdoorTerm = candidate.outdoorTimeSeconds * weights.outdoorWeight * (1.0 + 2.0 * effectiveDiscomfort)
        let floorTerm = Double(candidate.floorChanges) * weights.floorWeightSeconds
        let stairTerm = Double(candidate.stairFloors) * weights.stairWeightSeconds
        let busTerm = candidate.isBus ? weights.busPenaltySeconds : 0.0

        return candidate.timeSeconds + outdoorTerm + floorTerm + stairTerm + busTerm
    }

    /// Evaluates Pareto dominance to remove clearly inferior routes (§4.8.11, RANK-4).
    ///
    /// "A route is dropped if another route is no slower, has no more outdoor time and
    /// no more floor changes, and is strictly better on at least one."
    ///
    /// - Parameters:
    ///   - candidate: The route candidate being evaluated for removal.
    ///   - other: The competing candidate compared against.
    /// - Returns: True if `candidate` is strictly dominated by `other` and should be dropped.
    public static func isClearlyInferior(
        candidate: RouteCandidate,
        comparedTo other: RouteCandidate
    ) -> Bool {
        guard candidate.isValid, other.isValid else { return false }

        // Other is no worse on all three metrics:
        let noWorseTime = other.timeSeconds <= candidate.timeSeconds
        let noWorseOutdoor = other.outdoorTimeSeconds <= candidate.outdoorTimeSeconds
        let noWorseFloors = other.floorChanges <= candidate.floorChanges

        // And strictly better on at least one:
        let strictlyBetterTime = other.timeSeconds < candidate.timeSeconds
        let strictlyBetterOutdoor = other.outdoorTimeSeconds < candidate.outdoorTimeSeconds
        let strictlyBetterFloors = other.floorChanges < candidate.floorChanges

        return noWorseTime && noWorseOutdoor && noWorseFloors && (strictlyBetterTime || strictlyBetterOutdoor || strictlyBetterFloors)
    }
}
