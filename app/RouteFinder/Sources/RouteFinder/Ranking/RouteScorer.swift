import Foundation

/// Pure functional scoring and dominance evaluation for candidate routes (§4.8.11, RANK-3, RANK-4).
extension RouteCandidate {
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
    ///   - weights: Effective weights from RANK-1.
    ///   - weather: Optional weather context. If nil or unavailable, discomfort is 0.0.
    /// - Returns: Score in felt seconds.
    public func score(
        weights: EffectiveWeights,
        weather: WeatherContext? = nil
    ) -> Double {
        guard isValid else { return Double.infinity }

        // Discomfort is 0 when weather is missing, stale, or unavailable (§4.7.1, §4.8.11)
        let rawDiscomfort = weather?.status == .fresh ? (weather?.discomfort ?? 0.0) : 0.0
        let effectiveDiscomfort = rawDiscomfort.isFinite ? max(0.0, min(1.0, rawDiscomfort)) : 0.0

        let outdoorTerm = outdoorTimeSeconds * weights.outdoorWeight * (1.0 + 2.0 * effectiveDiscomfort)
        let floorTerm = Double(floorChanges) * weights.floorWeightSeconds
        let stairTerm = Double(stairFloors) * weights.stairWeightSeconds
        let busTerm = isBus ? weights.busPenaltySeconds : 0.0

        return timeSeconds + outdoorTerm + floorTerm + stairTerm + busTerm
    }

    /// Evaluates Pareto dominance to remove clearly inferior routes (§4.8.11, RANK-4).
    ///
    /// "A route is dropped if another route is no slower, has no more outdoor time and
    /// no more floor changes, and is strictly better on at least one."
    ///
    /// - Parameters:
    ///   - other: The competing candidate compared against.
    /// - Returns: True if this candidate is strictly dominated by `other` and should be dropped.
    public func isClearlyInferior(to other: RouteCandidate) -> Bool {
        guard isValid, other.isValid else { return false }

        // Other is no worse on all three metrics:
        let noWorseTime = other.timeSeconds <= timeSeconds
        let noWorseOutdoor = other.outdoorTimeSeconds <= outdoorTimeSeconds
        let noWorseFloors = other.floorChanges <= floorChanges

        // And strictly better on at least one:
        let strictlyBetterTime = other.timeSeconds < timeSeconds
        let strictlyBetterOutdoor = other.outdoorTimeSeconds < outdoorTimeSeconds
        let strictlyBetterFloors = other.floorChanges < floorChanges

        return noWorseTime && noWorseOutdoor && noWorseFloors && (strictlyBetterTime || strictlyBetterOutdoor || strictlyBetterFloors)
    }
}
