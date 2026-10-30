import MapStore

public enum RouteIndexError: Error, Equatable {
    case danglingReference(String)
    case brokenProperty(String)
}

/// A package edge's static facts, at its position in `edge_id` order.
struct EdgeFacts: Sendable {
    let edgeID: Int
    let from: Int
    let to: Int
    let kind: Edge.Kind
    let transitionType: Edge.TransitionType?
    let lengthMM: Int
    let stepFree: Bool
    let minClearWidthM: Double?
    let building: String?
    let isPublic: Bool
    let exitOnly: Bool
    let shape: [(x: Double, y: Double)]
}

/// One direction of an edge (or of a part of a split edge), with its standard cost.
struct Half: Sendable, Hashable {
    let from: Int
    let to: Int
    let edge: Int
    let part: Int
    let forward: Bool
    let lengthMM: Int
    let cost: Int
}

/// Route search's own index, derived once from the shared graph and only read afterwards. Everything is a flat array
/// indexed by slot (a node's position in `node_id` order) or by edge position (`edge_id` order).
struct RouteIndex: Sendable {
    let checksum: String
    let nodeIDs: [Int]
    let slotOf: [Int: Int]
    let xMM: [Int]
    let yMM: [Int]
    let x: [Double]
    let y: [Double]
    let halfLevel: [Int?]
    let floorID: [String?]
    let building: [String?]
    let kind: [Node.Kind]
    let edges: [EdgeFacts]
    let edgeOf: [Int: Int]
    /// Half-edges grouped by their starting slot: `halves[firstHalf[slot] ..< firstHalf[slot + 1]]`, sorted by edge_id.
    let firstHalf: [Int]
    let halves: [Half]
    /// The connected part of the public graph each slot belongs to, ignoring constraints, exclusions and direction.
    let part: [Int]
    let landings: [String: [Int]]

    var count: Int { nodeIDs.count }

    func outgoing(_ slot: Int) -> ArraySlice<Half> {
        slot < count ? halves[firstHalf[slot] ..< firstHalf[slot + 1]] : []
    }
}

extension RouteIndex {
    /// Fails loudly, rather than routing on a bad map, when a reference dangles or a package property the search
    /// relies on is broken.
    static func build(_ graph: MapGraph) -> Result<RouteIndex, RouteIndexError> {
        Result { () throws(RouteIndexError) -> RouteIndex in
            let nodes = graph.nodes.sorted { $0.nodeID < $1.nodeID }
            let slotOf = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1.nodeID, $0) })
            let buildingOf = Dictionary(uniqueKeysWithValues: graph.floors.map { ($0.floorID, $0.buildingID) })
            let building = try nodes.map { node throws(RouteIndexError) -> String? in
                guard let floorID = node.floorID else { return nil }
                guard let building = buildingOf[floorID] else {
                    throw .danglingReference("node \(node.nodeID) on unknown floor \(floorID)")
                }
                return building
            }
            let xMM = nodes.map { millimetres($0.x) }, yMM = nodes.map { millimetres($0.y) }
            let halfLevel = nodes.map { $0.level.map { Int(($0 * 2).rounded()) } }

            let packageEdges = graph.edges.sorted { $0.edgeID < $1.edgeID }
            var edgeCount = [Int](repeating: 0, count: nodes.count)
            var spurCount = [Int](repeating: 0, count: nodes.count)
            let edges = try packageEdges.map { edge throws(RouteIndexError) -> EdgeFacts in
                guard let from = slotOf[edge.fromNode], let to = slotOf[edge.toNode] else {
                    throw .danglingReference("edge \(edge.edgeID) joins an unknown node")
                }
                edgeCount[from] += 1
                edgeCount[to] += 1
                if edge.kind == .spur { spurCount[to] += 1 }
                let (a, b) = (nodes[from], nodes[to])
                if edge.kind == .spur || edge.kind == .transition {
                    guard edge.lengthM == 0, a.x == b.x, a.y == b.y else {
                        throw .brokenProperty("\(edge.kind) \(edge.edgeID) has length or joins two points")
                    }
                    let feature: Node.Kind = switch edge.transitionType {
                    case nil: .room
                    case .connector: .connector
                    case .entrance: .entrance
                    case .stair, .elevator, .ramp: .vertical
                    }
                    guard a.kind == .attach, b.kind == feature else {
                        throw .brokenProperty("\(edge.kind) \(edge.edgeID) does not run from attach node to \(feature)")
                    }
                }
                if edge.kind == .stair || edge.kind == .elevator, halfLevel[from] == nil || halfLevel[to] == nil {
                    throw .brokenProperty("\(edge.kind) \(edge.edgeID) has an end with no level")
                }
                let chord = squareRootUp(squaredDistance(xMM[from], yMM[from], xMM[to], yMM[to]))
                guard millimetres(edge.lengthM) + 1 >= chord else {
                    throw .brokenProperty("edge \(edge.edgeID) is shorter than the straight line between its ends")
                }
                return EdgeFacts(
                    edgeID: edge.edgeID, from: from, to: to, kind: edge.kind, transitionType: edge.transitionType,
                    lengthMM: max(millimetres(edge.lengthM), chord), stepFree: edge.stepFree,
                    minClearWidthM: edge.minClearWidthM,
                    building: building[from] != nil && building[from] == building[to] ? building[from] : nil,
                    isPublic: edge.access == .public, exitOnly: edge.exitOnly, shape: parseShape(edge.shape))
            }
            for (slot, node) in nodes.enumerated() where node.kind == .room {
                guard edgeCount[slot] == 1, spurCount[slot] == 1 else {
                    throw .brokenProperty("room node \(node.nodeID) is not a dead end on one spur")
                }
            }

            var outgoing = [[Half]](repeating: [], count: nodes.count)
            for (position, edge) in edges.enumerated() where edge.isPublic {
                let climb = (halfLevel[edge.to] ?? 0) - (halfLevel[edge.from] ?? 0)
                let cost = { (forward: Bool) in
                    standardCost(edge.kind, edge.transitionType, lengthMM: edge.lengthMM, forward: forward,
                                 climb: forward ? climb : -climb)
                }
                outgoing[edge.from].append(Half(from: edge.from, to: edge.to, edge: position, part: 0, forward: true,
                                                lengthMM: edge.lengthMM, cost: cost(true)))
                if !edge.exitOnly {
                    outgoing[edge.to].append(Half(from: edge.to, to: edge.from, edge: position, part: 0, forward: false,
                                                  lengthMM: edge.lengthMM, cost: cost(false)))
                }
            }
            let halves = outgoing.flatMap { $0.sorted { ($0.edge, $0.forward ? 0 : 1) < ($1.edge, $1.forward ? 0 : 1) } }
            let firstHalf = outgoing.reduce(into: [0]) { $0.append($0.last! + $1.count) }

            var landings: [String: [Int]] = [:]
            for landing in graph.landings {
                guard let slot = slotOf[landing.nodeID] else {
                    throw .danglingReference("landing of \(landing.vlinkID) on unknown node \(landing.nodeID)")
                }
                landings[landing.vlinkID, default: []].append(slot)
            }

            return RouteIndex(
                checksum: graph.checksum, nodeIDs: nodes.map(\.nodeID), slotOf: slotOf, xMM: xMM, yMM: yMM,
                x: nodes.map(\.x), y: nodes.map(\.y), halfLevel: halfLevel, floorID: nodes.map(\.floorID),
                building: building, kind: nodes.map(\.kind), edges: edges,
                edgeOf: Dictionary(uniqueKeysWithValues: edges.enumerated().map { ($1.edgeID, $0) }),
                firstHalf: firstHalf, halves: halves, part: connectedParts(nodes.count, edges.filter(\.isPublic)),
                landings: landings)
        }
    }
}

func parseShape(_ shape: String) -> [(x: Double, y: Double)] {
    shape.split(separator: ";").map { point in
        let xy = point.split(separator: " ").compactMap { Double($0) }
        return (xy.first ?? 0, xy.last ?? 0)
    }
}

/// Union-find over public edges; each part is named by its lowest slot, so labels never depend on edge order.
func connectedParts(_ count: Int, _ edges: [EdgeFacts]) -> [Int] {
    var parent = Array(0..<count)
    func root(_ slot: Int) -> Int {
        var slot = slot
        while parent[slot] != slot {
            parent[slot] = parent[parent[slot]]
            slot = parent[slot]
        }
        return slot
    }
    for edge in edges {
        let (a, b) = (root(edge.from), root(edge.to))
        if a != b { parent[max(a, b)] = min(a, b) }
    }
    return (0..<count).map(root)
}
