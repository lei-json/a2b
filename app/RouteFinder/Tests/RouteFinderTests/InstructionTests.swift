import Foundation
import MapStore
@testable import RouteFinder
import Testing

private func trips(_ graph: MapGraph, _ finder: RouteSearch) throws -> [RoutePath] {
    let east = Endpoint(x: 276498, y: 4685981, maxSnapDistanceM: 20)
    return try ["DOW-2001", "DOW-2114", "GGBL-1640"].map { room in
        try #require(finder.baselineRoute(from: east, to: Endpoint(node: try graph.node(room)), constraints: none).path)
    } + [try #require(finder.baselineRoute(from: Endpoint(node: try graph.node("GGBL-1640")),
                                           to: Endpoint(node: try graph.node("DOW-2029")), constraints: none).path)]
}

@Test func outdoorToDowReadsAsOneSentencePerStepInWalkingOrder() throws {
    let (graph, finder) = try loadFinder("A2B_PACKAGE")
    let east = Endpoint(x: 276498, y: 4685981, maxSnapDistanceM: 20)
    let path = try #require(finder.baselineRoute(from: east, to: Endpoint(node: try graph.node("DOW-2001")), constraints: none).path)
    let steps = InstructionSynthesizer.instructions(for: path, in: graph)
    let texts = steps.map(\.text)

    #expect(texts.contains { $0.hasPrefix("Continue along the path") })
    #expect(!texts.contains { $0.contains("Pass through") })
    // The door is one step, after the outdoor walk and before the first hallway.
    let door = try #require(steps.firstIndex { $0.kind == .enterBuilding })
    #expect(steps[door - 1].floorID == nil && steps[door].floorLabel == "1" && steps[door + 1].floorLabel == "1")
    let connector = try #require(steps.first { $0.kind == .takeConnector })
    #expect(connector.text == "Take the connector into Herbert H. Dow Building, floor 2, the same level as GG Brown Laboratory floor 1")
    #expect(connector.floorLabel == "2")
    #expect(try #require(steps.first { $0.kind == .enterBuilding }).text.hasSuffix("nter GG Brown Laboratory, floor 1"))
    #expect(try #require(steps.last).text == "Arrive at room 2001")
    let outdoor = try #require(steps.first { $0.text.hasPrefix("Continue along the path") })
    #expect(outdoor.landmark == nil && outdoor.floorLabel == nil)
}

@Test func everyStepCoversItsEdgesOnceRoundsAndNamesNoInternalIDs() throws {
    let (graph, finder) = try loadFinder("A2B_PACKAGE")
    for path in try trips(graph, finder) {
        let steps = InstructionSynthesizer.instructions(for: path, in: graph)
        #expect(steps.first?.kind == .start && steps.last?.kind == .arrive)
        #expect(steps.flatMap(\.edgeOccurrences) == Array(path.halfEdges.indices))
        #expect(steps.reduce(0) { $0 + $1.timeMS } == path.metrics.timeMS)
        #expect(steps.allSatisfy { $0.distanceM % 5 == 0 })
        // Short walking steps merge, and an announcement keeps its own tap.
        #expect(steps.filter { $0.kind == .proceed && $0.distanceM < 5 }.isEmpty)
        #expect(!steps.contains { $0.text.contains("GGBL-") || $0.text.contains("DOW-") || $0.text.contains("-E-") })
        #expect(!steps.contains { $0.text.hasSuffix(".") || $0.text.contains("floor 1 ") })
        for step in steps where step.floorID != nil && step.kind != .start && step.kind != .arrive {
            let landmark = try #require(step.landmark)
            #expect(!landmark.isPrivate && landmark.suiteParent == nil && landmark.floorID == step.floorID)
        }
    }
}

@Test func shortStepsMergeIntoTheNextTurnWithoutLosingATurn() throws {
    let graph = turnGraph()
    let finder = try RouteSearch.build(graph).get()
    // 2 m east, left for 20 m north, right for 3 m east, left for 20 m north.
    let path = try #require(finder.baselineRoute(from: Endpoint(node: 1), to: Endpoint(node: 5), constraints: none).path)
    let steps = InstructionSynthesizer.instructions(for: path, in: graph)
    #expect(steps.map(\.text) == ["Start along the route", "In a few steps, turn left", "Turn right, then turn left", "Arrive at your destination"])
    #expect(steps.map(\.distanceM) == [0, 20, 25, 0])
    #expect(steps.flatMap(\.edgeOccurrences) == Array(path.halfEdges.indices))
}

@Test func arrivalNamesASuiteMemberAndItsParent() throws {
    let (graph, finder) = try loadFinder("A2B_PACKAGE")
    let suite = try #require(graph.directory.rooms.first { $0.suiteParent != nil && !$0.isPrivate })
    let parent = try #require(graph.directory.rooms.first { $0.roomID == suite.suiteParent })
    let from = try #require(graph.directory.rooms.first { $0.floorID == suite.floorID && $0.nodeID != suite.nodeID && !$0.isPrivate && $0.suiteParent == nil })
    guard !parent.isPrivate else { return }
    let path = try #require(finder.baselineRoute(from: Endpoint(node: from.nodeID), to: Endpoint(node: suite.nodeID), constraints: none).path)
    let last = try #require(InstructionSynthesizer.instructions(for: path, in: graph, destination: suite).last)
    #expect(last.text == "Arrive at room \(suite.number), inside \(parent.number)")
}

/// A 3-way junction every few metres, so turn wording and the 5 m merge rule can be read directly.
private func turnGraph() -> MapGraph {
    let floor = Floor(floorID: "A-1", buildingID: "A", label: "1", level: 1, floorHeightM: 4, floorplanImage: "",
                      imageLeft: 0, imageBottom: 0, imageRight: 0, imageTop: 0)
    let points: [(Int, Double, Double)] = [(1, 0, 0), (2, 2, 0), (3, 2, 20), (4, 5, 20), (5, 5, 40), (6, 2, -5), (7, 9, 20), (8, 20, 0)]
    let nodes = points.map { Node(nodeID: $0.0, kind: .junction, floorID: "A-1", level: 1, x: $0.1, y: $0.2, refID: nil) }
    func edge(_ id: Int, _ a: Int, _ b: Int) -> Edge {
        let (pa, pb) = (points.first { $0.0 == a }!, points.first { $0.0 == b }!)
        let degrees = (atan2(pb.1 - pa.1, pb.2 - pa.2) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        return Edge(edgeID: id, fromNode: a, toNode: b, kind: .corridor, transitionType: nil, refID: nil,
                    lengthM: hypot(pb.1 - pa.1, pb.2 - pa.2), access: .public, stepFree: true, minClearWidthM: nil,
                    entry: .open, covered: true, widthM: 2, name: nil, shape: "\(pa.1) \(pa.2);\(pb.1) \(pb.2)",
                    startBearingDeg: degrees, endBearingDeg: degrees, exitOnly: false)
    }
    return MapGraph(nodes: nodes, edges: [edge(1, 1, 2), edge(2, 2, 3), edge(3, 3, 4), edge(4, 4, 5), edge(5, 2, 6),
                                          edge(6, 2, 8), edge(7, 4, 7), edge(8, 3, 7)],
                    floors: [floor], landings: [], checksum: "turns")
}
