extension RouteSearch {
    /// RANK-2's filter: drops alternatives too slow to offer or that mostly repeat a route already kept. A targeted
    /// alternative that differs by 30 s outside or a floor change stays, because that difference is why it was asked for.
    static func distinctAlternatives(_ generated: [RoutePath], baseline: RoutePath) -> [RoutePath] {
        var kept = [baseline]
        let targeted: Set<SearchLabel> = [.allIndoor, .mostlyOutdoor, .excludeStairs]
        for candidate in generated {
            guard Int64(candidate.costMS) * 2 <= Int64(baseline.costMS) * 3 + 600_000 else { continue }
            let novelTarget = !targeted.isDisjoint(with: candidate.labels)
                && kept.allSatisfy { prior in
                    abs(candidate.metrics.outdoorTimeMS - prior.metrics.outdoorTimeMS) >= 30_000
                        || candidate.metrics.floorChanges != prior.metrics.floorChanges
                }
            if !novelTarget && kept.contains(where: { overlapsMoreThan80Percent(candidate, $0) }) { continue }
            kept.append(candidate)
        }
        return Array(kept.dropFirst())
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
