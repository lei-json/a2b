import MapStore

/// One request's temporary nodes and the parts of the edges they split, kept beside the immutable index. Temporary
/// node i has slot `base + i` and node ID −(i + 1).
struct Overlay: Sendable {
    var base = 0
    var points: [(x: Double, y: Double)] = []
    /// The connected component of each temporary node: its edge's.
    var components: [Int] = []
    var halves: [Int: [Half]] = [:]
    /// Edges whose parts are in use: their whole half-edges are skipped, so a walk across a split edge has one path_id.
    var hidden: Set<Int> = []
}

/// Where a GPS fix or dropped pin lands on the outdoor network.
struct Snap: Sendable {
    let edge: Int
    let offsetM: Double
    let x: Double
    let y: Double
}

/// The nearest walkable outdoor edge by perpendicular distance to its shape in millimetres, ties to the lowest
/// edge_id, so a fix never lands on steps a step-free user cannot use or a path they reported blocked.
func snap(_ index: RouteIndex, x: Double, y: Double, maxDistanceM: Double? = nil, walkable: (Int) -> Bool) -> Snap? {
    // Refuse malformed map coordinates before distance conversion to integer millimetres can overflow.
    guard x.isFinite, y.isFinite, abs(x) <= 100_000_000, abs(y) <= 100_000_000 else { return nil }
    guard maxDistanceM.map({ $0.isFinite && $0 >= 0 }) ?? true else { return nil }
    var nearest: (distanceMM: Int, snap: Snap)?
    for (position, edge) in index.edges.enumerated()
    where edge.isPublic && (edge.kind == .outdoor || edge.kind == .entranceLink) && walkable(position) {
        var along = 0.0
        for (a, b) in zip(edge.shape, edge.shape.dropFirst()) {
            let (dx, dy) = (b.x - a.x, b.y - a.y)
            let squared = dx * dx + dy * dy
            let t = squared == 0 ? 0 : min(max(((x - a.x) * dx + (y - a.y) * dy) / squared, 0), 1)
            let (px, py) = (a.x + t * dx, a.y + t * dy)
            let distanceM = ((x - px) * (x - px) + (y - py) * (y - py)).squareRoot()
            if let maxDistanceM, distanceM > maxDistanceM { along += squared.squareRoot(); continue }
            let distanceMM = millimetres(distanceM)
            if distanceMM < nearest?.distanceMM ?? .max {
                nearest = (distanceMM, Snap(edge: position, offsetM: along + t * squared.squareRoot(), x: px, y: py))
            }
            along += squared.squareRoot()
        }
    }
    return nearest?.snap
}

/// Splits each snapped edge into numbered parts from its from_node end. Each part is measured along the shape by the
/// pinned rule, the last takes the stored length minus the others, and none is shorter than its straight line, so
/// the heuristic stays consistent on parts too.
func makeOverlay(_ index: RouteIndex, _ snaps: [Snap]) -> Overlay {
    guard !snaps.isEmpty else { return Overlay(base: index.count) }
    var overlay = Overlay(base: index.count, points: snaps.map { ($0.x, $0.y) },
                          components: snaps.map { index.component[index.edges[$0.edge].from] })
    let xMM = index.xMM + snaps.map { millimetres($0.x) }, yMM = index.yMM + snaps.map { millimetres($0.y) }
    for (position, members) in Dictionary(grouping: snaps.indices, by: { snaps[$0].edge }) {
        let edge = index.edges[position]
        let order = members.sorted { snaps[$0].offsetM < snaps[$1].offsetM }
        let ends = [edge.from] + order.map { index.count + $0 } + [edge.to]
        let marks = [0] + order.map { millimetres(snaps[$0].offsetM) }
        var lengths = zip(marks, marks.dropFirst()).map { $1 - $0 }
        lengths.append(edge.lengthMM - lengths.reduce(0, +))
        for (k, (a, b)) in zip(ends, ends.dropFirst()).enumerated() {
            let length = max(lengths[k], squareRootUp(squaredDistance(xMM[a], yMM[a], xMM[b], yMM[b])))
            let cost = { (forward: Bool) in
                standardCost(edge.kind, edge.transitionType, lengthMM: length, forward: forward, climb: 0)
            }
            overlay.halves[a, default: []].append(Half(from: a, to: b, edge: position, part: k + 1, forward: true,
                                                       lengthMM: length, cost: cost(true)))
            if !edge.exitOnly {
                overlay.halves[b, default: []].append(Half(from: b, to: a, edge: position, part: k + 1, forward: false,
                                                           lengthMM: length, cost: cost(false)))
            }
        }
        overlay.hidden.insert(position)
    }
    overlay.halves = overlay.halves.mapValues {
        $0.sorted { ($0.edge, $0.part, $0.forward ? 0 : 1) < ($1.edge, $1.part, $1.forward ? 0 : 1) }
    }
    return overlay
}
