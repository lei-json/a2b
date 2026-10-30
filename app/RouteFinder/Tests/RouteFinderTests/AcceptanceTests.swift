import Foundation
import MapStore
@testable import RouteFinder
import Testing

/// IOPE-2's acceptance criterion, over every ordered pair of public nodes: the cost matches the independent Python
/// oracle, every edge is public in the package itself, rooms appear only at the ends, and running the pairs again in
/// reverse order gives the same path_ids.
@Test(arguments: [("A2B_PACKAGE", "A2B_EXPECTED_PACKAGE"), ("A2B_FIXTURE", "A2B_EXPECTED_FIXTURE")])
func everyPairMatchesTheOracle(package: String, expected: String) throws {
    let (graph, finder) = try loadFinder(package)
    let rows = try expectedCosts(at: dataURL(expected))
    let access = Dictionary(uniqueKeysWithValues: graph.edges.map { ($0.edgeID, $0.access) })
    let rooms = Set(graph.nodes.filter { $0.kind == .room }.map(\.nodeID))
    var failures: [String] = []
    var pathIDs: [String?] = []
    for row in rows {
        let path = finder.baselineRoute(from: Endpoint(node: row.from), to: Endpoint(node: row.to), constraints: none).path
        pathIDs.append(path?.pathID)
        if path?.costMS != row.cost { failures.append("\(row.from) → \(row.to): \(path?.costMS as Any) ≠ \(row.cost as Any)") }
        guard let path else { continue }
        if path.halfEdges.contains(where: { access[$0.edgeID] != .public }) { failures.append("\(row.from) → \(row.to): private") }
        if path.nodeIDs.dropFirst().dropLast().contains(where: rooms.contains) {
            failures.append("\(row.from) → \(row.to): passes through a room")
        }
    }
    for (row, pathID) in zip(rows, pathIDs).reversed()
    where finder.baselineRoute(from: Endpoint(node: row.from), to: Endpoint(node: row.to), constraints: none).path?.pathID
        != pathID {
        failures.append("\(row.from) → \(row.to): path_id changed on the second run")
    }
    #expect(failures.isEmpty, "\(failures.count) failures, first: \(failures.prefix(10))")
    #expect(!rows.isEmpty)
}

/// IOPE-A1, checked independently: the Python oracle applies step-free, the 0.9 m width limit and the elevator
/// exclusion with its own filter, so a bug in `allows` cannot pass by agreeing with itself. Files are
/// `constrained_<0|1>_<none|0.9>_<none|DOW-ELEV-1>.csv` in A2B_EXPECTED_CONSTRAINED.
@Test(arguments: [false, true], [nil, 0.9])
func constrainedPairsMatchTheOracle(stepFree: Bool, minWidthM: Double?) throws {
    let (_, finder) = try loadFinder("A2B_FIXTURE")
    let directory = try dataURL("A2B_EXPECTED_CONSTRAINED")
    var failures: [String] = []
    for excluded in [nil, "DOW-ELEV-1"] {
        let name = "constrained_\(stepFree ? 1 : 0)_\(minWidthM.map { "\($0)" } ?? "none")_\(excluded ?? "none").csv"
        let file = directory.appending(path: name)
        try #require(FileManager.default.fileExists(atPath: file.path), "missing \(name)")
        let constraints = Constraints(stepFree: stepFree, minWidthM: minWidthM, excludedVerticalLinks: excluded.map { [$0] } ?? [])
        for (from, to, cost) in try expectedCosts(at: file) {
            let found = finder.baselineRoute(from: Endpoint(node: from), to: Endpoint(node: to), constraints: constraints)
            if found.path?.costMS != cost { failures.append("\(name) \(from) → \(to): \(found) ≠ \(cost as Any)") }
        }
    }
    #expect(failures.isEmpty, "\(failures.count) failures, first: \(failures.prefix(5))")
}

/// IOPE-A1: on the multi-floor fixture, A* agrees with a plain Dijkstra under every combination of step-free, a
/// 0.9 m width limit and the elevator excluded.
@Test(arguments: [false, true], [nil, 0.9])
func constrainedPairsMatchDijkstra(stepFree: Bool, minWidthM: Double?) throws {
    let (_, finder) = try loadFinder("A2B_FIXTURE")
    let publicNodes = Set(finder.index.halves.map(\.from)).sorted().map { finder.index.nodeIDs[$0] }
    var failures: [String] = []
    for excluded in [[], ["DOW-ELEV-1"]] {
        let constraints = Constraints(stepFree: stepFree, minWidthM: minWidthM, excludedVerticalLinks: excluded)
        for origin in publicNodes {
            let other = try #require(publicNodes.first { $0 != origin })
            guard case .trip(let trip, _) = finder.resolve(Endpoint(node: origin), Endpoint(node: other), constraints)
            else { continue }
            let best = dijkstra(trip)
            for goal in publicNodes where goal != origin {
                let expected = best[try #require(finder.index.slotOf[goal])]
                let found = finder.baselineRoute(from: Endpoint(node: origin), to: Endpoint(node: goal),
                                                 constraints: constraints).path?.costMS
                if found != (expected == .max ? nil : expected) { failures.append("\(origin) → \(goal) \(constraints)") }
            }
        }
    }
    #expect(failures.isEmpty, "\(failures.count) failures, first: \(failures.prefix(5))")
}

func dijkstra(_ trip: Trip) -> [Int] {
    var best = [Int](repeating: .max, count: trip.count)
    var done = [Bool](repeating: false, count: trip.count)
    for start in trip.starts { best[start] = 0 }
    while let u = (0..<trip.count).filter({ !done[$0] && best[$0] < .max }).min(by: { best[$0] < best[$1] }) {
        done[u] = true
        trip.forEachOutgoing(u) { half in
            if trip.allows(half, trip.filter, .standard) { best[half.to] = min(best[half.to], best[u] + half.cost) }
        }
    }
    return best
}

/// The same requests in a fresh process must give the committed path_ids: catches any order leak, such as Set or
/// Dictionary iteration, that a single-process test cannot.
@Test func pathIDsMatchTheGoldenFile() throws {
    let (graph, finder) = try loadFinder("A2B_FIXTURE")
    let outdoor = try RouteSearch.build(outdoorGraph()).get()
    func route(_ from: String, _ to: Endpoint, _ constraints: Constraints = none) throws -> RoutePath? {
        finder.baselineRoute(from: Endpoint(node: try graph.node(from)), to: to, constraints: constraints).path
    }
    func room(_ refID: String) throws -> Endpoint { Endpoint(node: try graph.node(refID)) }
    let parallel = try #require(try route("DOW-301", room("DOW-302")))
    let requests: [(String, RoutePath?)] = try [
        ("dow101-dow201", route("DOW-101", room("DOW-201"))),
        ("dow101-dow501", route("DOW-101", room("DOW-501"))),
        ("dow101-dow501-step-free", route("DOW-101", room("DOW-501"), Constraints(stepFree: true))),
        ("dow501-dow101-no-elevator", route("DOW-501", room("DOW-101"), Constraints(excludedVerticalLinks: ["DOW-ELEV-1"]))),
        ("dow301-dow302", parallel),
        ("dow301-dow302-penalty-1", finder.alternativeRoutes(
            from: room("DOW-301"), to: room("DOW-302"), constraints: none, baseline: parallel,
            request: try #require(AlternativeRequest(penaltyRounds: 3))).paths.first),
        ("dow201-ggbl2201", route("DOW-201", room("GGBL-2201"))),
        ("dow401-ggbl-building", route("DOW-401", finder.buildingEndpoint("GGBL"))),
        // The GPS overlay is the one place a Dictionary is iterated, so its order must not leak into a path.
        ("outdoor-gps-same-edge", outdoor.baselineRoute(from: Endpoint(x: 14, y: 1), to: Endpoint(x: 18, y: 1),
                                                        constraints: none).path),
        ("outdoor-gps-b101-step-free", outdoor.baselineRoute(from: Endpoint(x: 19.6, y: -2), to: Endpoint(node: 15),
                                                             constraints: Constraints(stepFree: true)).path),
    ]
    let lines = requests.map { "\($0),\($1?.pathID ?? "none")" }
    let golden = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "golden_path_ids.txt"), encoding: .utf8)
    #expect(lines == golden.split(separator: "\n").map(String.init), "computed:\n\(lines.joined(separator: "\n"))")
}
