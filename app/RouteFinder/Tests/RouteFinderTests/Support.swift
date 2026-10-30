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

func loadFinder(_ variable: String) throws -> (graph: MapGraph, finder: RouteFinder) {
    let graph = try loadPackage(at: dataURL(variable)).get()
    return (graph, try RouteFinder.build(graph).get())
}

/// The oracle's `from_node,to_node,cost_ms` rows, with nil where there is no route.
func expectedCosts(_ variable: String) throws -> [(from: Int, to: Int, cost: Int?)] {
    try String(contentsOf: dataURL(variable), encoding: .utf8).split(separator: "\n").dropFirst().map { line in
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        return (Int(fields[0])!, Int(fields[1])!, Int(fields[2]))
    }
}

extension MapGraph {
    func node(_ refID: String, _ kind: Node.Kind = .room) -> Int {
        nodes.first { $0.refID == refID && $0.kind == kind }!.nodeID
    }

    func edge(_ id: Int) -> Edge { edges.first { $0.edgeID == id }! }
}

extension Outcome {
    var path: Path? {
        if case .path(let path) = self { path } else { nil }
    }
}

/// The in-memory outdoor fixture, since the converter cannot produce outdoor edges until CX-1. Building A (floor A-1,
/// and mezzanine A-1M at level 1.5 up a 3 m ramp) and building B (floor B-1) are joined indoors by a bridge through a
/// 0.5 m doorway, and outdoors from entrance to entrance by 20 m of path, the first 8 m covered. B also has an
/// exit-only entrance at (40, -5) onto a path round to its main entrance, and a stepped outdoor spur runs south from
/// (20, 0).
func outdoorGraph() -> MapGraph {
    let floors = [Floor(floorID: "A-1", buildingID: "A", label: "1", level: 1),
                  Floor(floorID: "A-1M", buildingID: "A", label: "1M", level: 1.5),
                  Floor(floorID: "B-1", buildingID: "B", label: "1", level: 1)]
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
        return Edge(edgeID: id, fromNode: from, toNode: to, kind: kind, transitionType: transition, lengthM: length,
                    stepFree: stepFree, covered: covered,
                    shape: shape.map { String(format: "%.3f %.3f", $0.0, $0.1) }.joined(separator: ";"),
                    exitOnly: exitOnly)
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
