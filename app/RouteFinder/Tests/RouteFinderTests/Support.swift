import Foundation
import MapStore
@testable import RouteFinder
import Testing

/// Build output is never committed: packages and oracle CSVs come from environment variables, and a missing file
/// fails the test rather than skipping it, so CI can never pass without data.
func dataURL(_ variable: String) throws -> URL {
    let path = try #require(ProcessInfo.processInfo.environment[variable], "\(variable) is not set")
    try #require(FileManager.default.fileExists(atPath: path), "\(variable) points at a missing file: \(path)")
    return URL(filePath: path)
}

func loadFinder(_ variable: String) throws -> (graph: MapGraph, finder: RouteSearch) {
    let graph = try loadPackage(at: dataURL(variable)).get()
    return (graph, try RouteSearch.build(graph).get())
}

/// The oracle's `from_node,to_node,cost_ms` rows, with nil where there is no route. A malformed row records one
/// failure instead of crashing the run.
func expectedCosts(at url: URL) throws -> [(from: Int, to: Int, cost: Int?)] {
    try String(contentsOf: url, encoding: .utf8).split(separator: "\n").dropFirst().map { line in
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        try #require(fields.count == 3, "malformed oracle row \(line)")
        return (try #require(Int(fields[0])), try #require(Int(fields[1])), Int(fields[2]))
    }
}

extension MapGraph {
    func node(_ refID: String, _ kind: Node.Kind = .room) throws -> Int {
        try #require(nodes.first { $0.refID == refID && $0.kind == kind }, "no \(kind) node \(refID)").nodeID
    }

    func edge(_ id: Int) throws -> Edge { try #require(edges.first { $0.edgeID == id }, "no edge \(id)") }
}

extension Outcome {
    var path: RoutePath? {
        if case .path(let path) = self { path } else { nil }
    }
}

/// The in-memory outdoor fixture, since the converter cannot produce outdoor edges until CX-1. Building A (floor A-1,
/// and mezzanine A-1M at level 1.5 up a 3 m ramp) and building B (floor B-1) are joined indoors by a bridge through a
/// 0.5 m doorway, and outdoors from entrance to entrance by 20 m of path, the first 8 m covered. B also has an
/// exit-only entrance at (40, -5) onto a path round to its main entrance, and a stepped outdoor spur runs south from
/// (20, 0).
func outdoorGraph() -> MapGraph {
    let floors = [("A-1", "A", "1", 1.0), ("A-1M", "A", "1M", 1.5), ("B-1", "B", "1", 1.0)].map { id, building, label, level in
        Floor(floorID: id, buildingID: building, label: label, level: level, floorHeightM: 4, floorplanImage: "",
              imageLeft: 0, imageBottom: 0, imageRight: 0, imageTop: 0)
    }
    let nodes: [Node] = [
        (1, .attach, "A-1", 0, 0, nil), (2, .attach, "A-1", 5, 0, nil), (3, .room, "A-1", 5, 0, "A-101"),
        (4, .attach, "A-1", 10, 0, nil), (5, .entrance, "A-1", 10, 0, "A-E-MAIN"), (6, .attach, "A-1", 19.5, 5, nil),
        (7, .connector, "A-1", 19.5, 5, "A1-B1"), (8, .connector, "B-1", 20, 5, "A1-B1"), (9, .attach, "B-1", 20, 5, nil),
        (10, .attach, "B-1", 22, 5, nil), (11, .room, "B-1", 22, 5, "B-102"), (12, .attach, "B-1", 30, 0, nil),
        (13, .entrance, "B-1", 30, 0, "B-E-MAIN"), (14, .attach, "B-1", 35, 0, nil), (15, .room, "B-1", 35, 0, "B-101"),
        (17, .attach, "B-1", 40, -5, nil), (18, .entrance, "B-1", 40, -5, "B-E-EXIT"),
        (19, .junction, nil, 12, 0, nil), (20, .junction, nil, 20, 0, nil), (21, .junction, nil, 28, 0, nil),
        (22, .junction, nil, 40, -8, nil), (23, .junction, nil, 20, -4, nil),
        (24, .vertical, "A-1", 0, 0, "A-RAMP-1"), (25, .vertical, "A-1M", 0, -3, "A-RAMP-1"),
        (26, .attach, "A-1M", 0, -3, nil), (27, .attach, "A-1M", 1, -3, nil), (28, .room, "A-1M", 1, -3, "A-151"),
    ].map { id, kind, floor, x, y, ref in
        Node(nodeID: id, kind: kind, floorID: floor, level: floors.first { $0.floorID == floor }?.level, x: x, y: y,
             refID: ref)
    }
    func edge(_ id: Int, _ from: Int, _ to: Int, _ kind: Edge.Kind, _ points: [(Double, Double)] = [],
              transition: Edge.TransitionType? = nil, stepFree: Bool = true, covered: Bool = true,
              exitOnly: Bool = false) -> Edge {
        let (a, b) = (nodes.first { $0.nodeID == from }!, nodes.first { $0.nodeID == to }!)
        let shape = [(a.x, a.y)] + points + [(b.x, b.y)]
        let length = zip(shape, shape.dropFirst()).map { hypot($1.0 - $0.0, $1.1 - $0.1) }.reduce(0, +)
        return Edge(edgeID: id, fromNode: from, toNode: to, kind: kind, transitionType: transition, refID: nil,
                    lengthM: length, access: .public, stepFree: stepFree, minClearWidthM: nil, entry: .open,
                    covered: covered, widthM: 2.5, name: nil,
                    shape: shape.map { String(format: "%.3f %.3f", $0.0, $0.1) }.joined(separator: ";"),
                    startBearingDeg: nil, endBearingDeg: nil, exitOnly: exitOnly)
    }
    let edges = [
        edge(1, 1, 2, .corridor), edge(2, 2, 3, .spur), edge(3, 2, 4, .corridor),
        edge(4, 4, 5, .transition, transition: .entrance), edge(5, 4, 6, .corridor, [(10, 5)]),
        edge(6, 6, 7, .transition, transition: .connector), edge(7, 7, 8, .connector),
        edge(8, 9, 8, .transition, transition: .connector), edge(9, 9, 10, .corridor), edge(10, 10, 11, .spur),
        edge(11, 10, 12, .corridor, [(30, 5)]), edge(12, 12, 13, .transition, transition: .entrance),
        edge(13, 12, 14, .corridor), edge(14, 14, 15, .spur), edge(15, 14, 17, .corridor, [(40, 0)]),
        edge(16, 17, 18, .transition, transition: .entrance, exitOnly: true),
        edge(17, 5, 19, .entranceLink), edge(18, 19, 20, .outdoor), edge(19, 20, 21, .outdoor, covered: false),
        edge(20, 13, 21, .entranceLink, covered: false), edge(21, 21, 22, .outdoor, [(28, -8)], covered: false),
        edge(22, 18, 22, .entranceLink, covered: false), edge(23, 20, 23, .outdoor, stepFree: false, covered: false),
        edge(24, 1, 24, .transition, transition: .ramp), edge(25, 24, 25, .ramp),
        edge(26, 26, 25, .transition, transition: .ramp), edge(27, 26, 27, .corridor), edge(28, 27, 28, .spur),
    ]
    return MapGraph(nodes: nodes, edges: edges, floors: floors,
                    landings: [Landing(vlinkID: "A-RAMP-1", nodeID: 24, level: 1),
                               Landing(vlinkID: "A-RAMP-1", nodeID: 25, level: 1.5)],
                    checksum: "outdoor-fixture")
}

/// `outdoorGraph` as sessions need it, without touching the fixture's other uses: edges carry their references, rooms
/// are in the directory, and building A's footprint comes within 10 m of the outdoor path, so a fix can be close to a
/// wall (15, 3), inside one (5, 5), or more than 20 m from any path (20, 50).
func reroutingGraph() -> MapGraph {
    let base = outdoorGraph()
    let references = [4: "A-E-MAIN", 6: "A1-B1", 7: "A1-B1", 8: "A1-B1", 12: "B-E-MAIN", 16: "B-E-EXIT",
                      24: "A-RAMP-1", 25: "A-RAMP-1", 26: "A-RAMP-1"]
    let rooms = [Room(roomID: "A-101", buildingID: "A", floorID: "A-1", number: "101", nodeID: 3),
                 Room(roomID: "A-151", buildingID: "A", floorID: "A-1M", number: "151", nodeID: 28),
                 Room(roomID: "B-101", buildingID: "B", floorID: "B-1", number: "101", nodeID: 15),
                 Room(roomID: "B-102", buildingID: "B", floorID: "B-1", number: "102", nodeID: 11)]
    let buildings = [Building(buildingID: "A", name: "Alpha", footprint: "-5 -5;9 -5;9 8;-5 8;-5 -5", indoorMapped: true),
                     Building(buildingID: "B", name: "Beta", footprint: "31 -4;45 -4;45 8;31 8;31 -4", indoorMapped: true)]
    return MapGraph(nodes: base.nodes, edges: base.edges.map { $0.with(refID: references[$0.edgeID]) }, floors: base.floors,
                    landings: base.landings, checksum: base.checksum,
                    directory: MapDirectory(buildings: buildings, rooms: rooms))
}

extension Edge {
    /// A copy with some columns changed, for tests that break a map on purpose.
    func with(edgeID: Int? = nil, fromNode: Int? = nil, toNode: Int? = nil, lengthM: Double? = nil,
              transitionType: Edge.TransitionType?? = nil, refID: String?? = nil, stepFree: Bool? = nil) -> Edge {
        Edge(edgeID: edgeID ?? self.edgeID, fromNode: fromNode ?? self.fromNode, toNode: toNode ?? self.toNode, kind: kind,
             transitionType: transitionType ?? self.transitionType, refID: refID ?? self.refID, lengthM: lengthM ?? self.lengthM, access: access,
             stepFree: stepFree ?? self.stepFree, minClearWidthM: minClearWidthM, entry: entry, covered: covered, widthM: widthM,
             name: name, shape: shape, startBearingDeg: startBearingDeg, endBearingDeg: endBearingDeg, exitOnly: exitOnly)
    }
}
