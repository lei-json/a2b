import MapStore

/// The hard rules for one search run: the trip's constraints and the edges its exclusions block. They are filters,
/// not costs, so no profile can trade them away. The failure diagnosis re-runs with some of them relaxed.
struct Filter: Sendable {
    let stepFree: Bool
    let minWidthM: Double?
    /// Per edge position; empty when nothing is excluded or exclusions are relaxed.
    let blocked: [Bool]
    /// Excluded edges this run may still walk, in these directions only: the way out of a blocked span.
    var spanHalves: Set<Half> = []

    /// An unmeasured width passes and is flagged later (4.8.1).
    func meetsConstraints(_ edge: EdgeFacts) -> Bool {
        if stepFree && !edge.stepFree { return false }
        if let limit = minWidthM, let width = edge.minClearWidthM, width < limit { return false }
        return true
    }

    func passes(_ edge: EdgeFacts, at position: Int) -> Bool {
        meetsConstraints(edge) && (blocked.isEmpty || !blocked[position])
    }

    /// A span half waives the exclusion only, so a walk out never takes a step-free user down a stepped edge.
    func passes(_ half: Half, _ edge: EdgeFacts) -> Bool {
        passes(edge, at: half.edge) || (!spanHalves.isEmpty && spanHalves.contains(half) && meetsConstraints(edge))
    }

    func relaxing(stepFree dropStepFree: Bool = false, minWidth dropMinWidth: Bool = false,
                  exclusions dropExclusions: Bool = false) -> Filter {
        Filter(stepFree: stepFree && !dropStepFree, minWidthM: dropMinWidth ? nil : minWidthM,
               blocked: dropExclusions ? [] : blocked, spanHalves: spanHalves)
    }
}

/// A resolved request: map slots for its starts and goals, its overlay, and its hard rules. A class, because the
/// search's closures capture it at every step, and a struct holding the index retains each of its ~25 arrays per
/// capture (measured: the debug all-pairs run fell from 615 s to 406 s).
final class Trip: Sendable {
    let index: RouteIndex
    let overlay: Overlay
    let starts: [Int]
    let goals: [Int]
    let filter: Filter
    /// `filter` plus the span halves of this request; nil when there are none.
    let spanFilter: Filter?

    init(index: RouteIndex, overlay: Overlay, starts: [Int], goals: [Int], filter: Filter, spanFilter: Filter? = nil) {
        self.index = index
        self.overlay = overlay
        self.starts = starts
        self.goals = goals
        self.filter = filter
        self.spanFilter = spanFilter
    }

    var count: Int { index.count + overlay.points.count }

    func xMM(_ slot: Int) -> Int { slot < index.count ? index.xMM[slot] : millimetres(overlay.points[slot - index.count].x) }
    func yMM(_ slot: Int) -> Int { slot < index.count ? index.yMM[slot] : millimetres(overlay.points[slot - index.count].y) }
    func floorID(_ slot: Int) -> String? { slot < index.count ? index.floorID[slot] : nil }
    func component(_ slot: Int) -> Int {
        slot < index.count ? index.component[slot] : overlay.components[slot - index.count]
    }
    func nodeID(_ slot: Int) -> Int { slot < index.count ? index.nodeIDs[slot] : index.count - slot - 1 }

    /// The overlay first, then the index without the edges the overlay split.
    func forEachOutgoing(_ slot: Int, _ body: (Half) -> Void) {
        overlay.halves[slot]?.forEach(body)
        for half in index.outgoing(slot) where overlay.hidden.isEmpty || !overlay.hidden.contains(half.edge) {
            body(half)
        }
    }

    func allows(_ half: Half, _ filter: Filter, _ profile: CostProfile) -> Bool {
        let edge = index.edges[half.edge]
        let buildingAllowed = profile.restrictedBuildings.map { edge.building.map($0.contains) ?? true } ?? true
        let outdoorExposure = profile.excludesOutdoorExposure
            && (edge.kind == .outdoor || edge.kind == .entranceLink) && !edge.covered
        return buildingAllowed && !outdoorExposure && !profile.excludedKinds.contains(edge.kind)
            && filter.passes(half, edge)
    }
}

/// Binary min-heap ordered by (estimated total, cost so far, slot), all whole numbers, so ties always break the same
/// way.
struct Heap {
    struct Entry: Comparable {
        let f: Int
        let g: Int
        let slot: Int

        static func < (a: Entry, b: Entry) -> Bool {
            a.f != b.f ? a.f < b.f : a.g != b.g ? a.g < b.g : a.slot < b.slot
        }
    }

    private var items: [Entry] = []

    var isEmpty: Bool { items.isEmpty }

    mutating func push(_ f: Int, _ g: Int, _ slot: Int) {
        items.append(Entry(f: f, g: g, slot: slot))
        var child = items.count - 1
        while child > 0, items[child] < items[(child - 1) / 2] {
            items.swapAt(child, (child - 1) / 2)
            child = (child - 1) / 2
        }
    }

    mutating func pop() -> Entry {
        let top = items[0]
        let last = items.removeLast()
        guard !items.isEmpty else { return top }
        items[0] = last
        var parent = 0
        while true {
            let (left, right) = (2 * parent + 1, 2 * parent + 2)
            var smallest = parent
            if left < items.count, items[left] < items[smallest] { smallest = left }
            if right < items.count, items[right] < items[smallest] { smallest = right }
            if smallest == parent { return top }
            items.swapAt(parent, smallest)
            parent = smallest
        }
    }
}

/// A* from every start at cost 0 to the first goal off the queue. A record is replaced only by a strictly cheaper one,
/// so among equal-cost paths the first found wins, fixed by the heap order and the sorted neighbour lists.
/// Entrance selection uses walked millimetres with a zero heuristic, independent of travel-time penalties.
func search(_ trip: Trip, _ filter: Filter, _ profile: CostProfile, shortestDistance: Bool = false) -> [Half]? {
    let goals = trip.goals.map { (x: trip.xMM($0), y: trip.yMM($0)) }
    var isGoal = [Bool](repeating: false, count: trip.count)
    for goal in trip.goals { isGoal[goal] = true }
    var estimate = [Int](repeating: -1, count: trip.count)
    func h(_ slot: Int) -> Int {
        if shortestDistance { return 0 }
        if estimate[slot] < 0 {
            let (x, y) = (trip.xMM(slot), trip.yMM(slot))
            var nearest = Int.max
            for goal in goals { nearest = min(nearest, estimateMS(squareRoot(squaredDistance(x, y, goal.x, goal.y)))) }
            estimate[slot] = nearest
        }
        return estimate[slot]
    }
    let index = trip.index
    var best = [Int](repeating: .max, count: trip.count)
    var cameFrom = [Half?](repeating: nil, count: trip.count)
    var queue = Heap()
    for start in trip.starts {
        best[start] = 0
        queue.push(h(start), 0, start)
    }
    while !queue.isEmpty {
        let entry = queue.pop()
        let (g, u) = (entry.g, entry.slot)
        if g > best[u] { continue }
        if isGoal[u] {
            var path: [Half] = []
            var slot = u
            while let half = cameFrom[slot] {
                path.append(half)
                slot = half.from
            }
            return path.reversed()
        }
        trip.forEachOutgoing(u) { half in
            guard trip.allows(half, filter, profile) else { return }
            let cost = shortestDistance ? half.lengthMM
                : (profile.keepsStandardCosts ? half.cost : profile.cost(half, index.edges[half.edge]))
            let g2 = g + cost
            if g2 < best[half.to] {
                best[half.to] = g2
                cameFrom[half.to] = half
                queue.push(g2 + h(half.to), g2, half.to)
            }
        }
    }
    return nil
}

/// `destination_reached`: a goal within 5 m of walked length (not cost), expanding only nodes on the origin's floor.
/// A goal counts on any floor, because a building's entrance nodes carry its floor while standing outside. A goal
/// within reach along a walk out of a blocked span is still reachable, so the span halves count too.
func reachesGoal(_ trip: Trip, withinMM limit: Int = 5000) -> Bool {
    let filter = trip.spanFilter ?? trip.filter
    var isGoal = [Bool](repeating: false, count: trip.count)
    for goal in trip.goals { isGoal[goal] = true }
    var walked = [Int](repeating: .max, count: trip.count)
    var floor = [String?](repeating: nil, count: trip.count)
    var queue = Heap()
    for start in trip.starts {
        walked[start] = 0
        floor[start] = trip.floorID(start)
        queue.push(0, 0, start)
    }
    while !queue.isEmpty {
        let entry = queue.pop()
        let (d, u) = (entry.g, entry.slot)
        if d > walked[u] { continue }
        if isGoal[u] { return true }
        trip.forEachOutgoing(u) { half in
            let (d2, v) = (d + half.lengthMM, half.to)
            guard trip.allows(half, filter, .standard), d2 <= limit, isGoal[v] || trip.floorID(v) == floor[u],
                  d2 < walked[v] else { return }
            walked[v] = d2
            floor[v] = floor[u]
            queue.push(d2, d2, v)
        }
    }
    return false
}
