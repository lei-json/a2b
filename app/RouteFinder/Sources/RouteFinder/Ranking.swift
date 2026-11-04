/// Whether the trip has an alternatives-triggering preference.
public enum RoutePreference: Sendable, Hashable {
    case fastest, balanced, stayIndoors
}

/// The RANK-2 inputs that affect whether and which alternative searches run.
public struct RankingRequest: Sendable, Hashable {
    public let preference: RoutePreference?
    public let weatherTriggered: Bool
    public let fewerFloorChanges: Bool

    public init(preference: RoutePreference?, weatherTriggered: Bool = false, fewerFloorChanges: Bool = false) {
        self.preference = preference
        self.weatherTriggered = weatherTriggered
        self.fewerFloorChanges = fewerFloorChanges
    }
}

extension RouteSearch {
    /// Returns the baseline plus distinct, sufficiently fast alternatives found by RouteSearch.
    public func rankedRoutes(from origin: Endpoint, to destination: Endpoint, constraints: Constraints,
                             baseline: RoutePath, request: RankingRequest) -> [RoutePath] {
        guard request.weatherTriggered || (request.preference != nil && request.preference != .fastest),
              let alternativeRequest = AlternativeRequest(allIndoor: true, mostlyOutdoor: true,
                                                          excludeStairs: request.fewerFloorChanges,
                                                          penaltyRounds: 3) else { return [baseline] }

        let generated = alternativeRoutes(from: origin, to: destination, constraints: constraints,
                                          baseline: baseline, request: alternativeRequest)
        var kept = [baseline]
        var seen = Set([baseline.pathID])
        let targeted: Set<SearchLabel> = [.allIndoor, .mostlyOutdoor, .excludeStairs]

        for candidate in generated.paths where seen.insert(candidate.pathID).inserted {
            guard Int64(candidate.costMS) * 2 <= Int64(baseline.costMS) * 3 + 600_000 else { continue }
            let novelTarget = !targeted.isDisjoint(with: candidate.labels)
                && kept.allSatisfy { prior in
                    abs(candidate.metrics.outdoorTimeMS - prior.metrics.outdoorTimeMS) >= 30_000
                        || candidate.metrics.floorChanges != prior.metrics.floorChanges
                }
            if !novelTarget && kept.contains(where: { overlapsMoreThan80Percent(candidate, $0) }) { continue }
            kept.append(candidate)
        }
        return kept
    }
}

private struct SegmentID: Hashable {
    let edgeID: Int
    let part: Int
}

private func overlapsMoreThan80Percent(_ first: RoutePath, _ second: RoutePath) -> Bool {
    let secondLengths = Dictionary(uniqueKeysWithValues: zip(second.halfEdges, second.segmentLengthsMM).map {
        (SegmentID(edgeID: $0.edgeID, part: $0.part), $1)
    })
    let sharedMM = zip(first.halfEdges, first.segmentLengthsMM).reduce(into: 0) { total, segment in
        let (halfEdge, length) = segment
        if let otherLength = secondLengths[SegmentID(edgeID: halfEdge.edgeID, part: halfEdge.part)] {
            total += min(length, otherLength)
        }
    }
    let shorterMM = min(first.metrics.distanceMM, second.metrics.distanceMM)
    return shorterMM > 0 && Int64(sharedMM) * 5 > Int64(shorterMM) * 4
}
