import MapStore

/// Which hard rules apply to one search run; the failure diagnosis re-runs with some of them dropped.
struct Filter: Sendable {
    var stepFree: Bool
    var minWidthM: Double?
    var exclusions: Bool
}

/// A resolved request: map slots for its starts and goals, its overlay, and the edges its exclusions block. A class,
/// so the search's closures share one reference instead of copying every array at each step.
final class Trip: Sendable {
    let index: RouteIndex
    let overlay: Overlay
    let starts: [Int]
    let goals: [Int]
    let blocked: [Bool]

    init(index: RouteIndex, overlay: Overlay, starts: [Int], goals: [Int], blocked: [Bool]) {
        self.index = index
        self.overlay = overlay
        self.starts = starts
        self.goals = goals
        self.blocked = blocked
    }

    var count: Int { index.count + overlay.points.count }

    func xMM(_ slot: Int) -> Int { slot < index.count ? index.xMM[slot] : millimetres(overlay.points[slot - index.count].x) }
    func yMM(_ slot: Int) -> Int { slot < index.count ? index.yMM[slot] : millimetres(overlay.points[slot - index.count].y) }
    func floorID(_ slot: Int) -> String? { slot < index.count ? index.floorID[slot] : nil }
    func part(_ slot: Int) -> Int { slot < index.count ? index.part[slot] : overlay.parts[slot - index.count] }
    func nodeID(_ slot: Int) -> Int { slot < index.count ? index.nodeIDs[slot] : index.count - slot - 1 }

    /// The overlay first, then the index without the edges the overlay split.
    func forEachOutgoing(_ slot: Int, _ body: (Half) -> Void) {
        overlay.halves[slot]?.forEach(body)
        for half in index.outgoing(slot) where overlay.hidden.isEmpty || !overlay.hidden.contains(half.edge) {
            body(half)
        }
    }

    /// The hard constraints are filters, not costs, so no profile can trade them away.
    func allows(_ half: Half, _ filter: Filter, _ profile: CostProfile) -> Bool {
        (profile.excludedKinds.isEmpty || !profile.excludedKinds.contains(index.edges[half.edge].kind))
            && (!filter.stepFree || index.edges[half.edge].stepFree)
            && !(filter.minWidthM.map { limit in index.edges[half.edge].minClearWidthM.map { $0 < limit } ?? false } ?? false)
            && !(filter.exclusions && !blocked.isEmpty && blocked[half.edge])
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
func search(_ trip: Trip, _ filter: Filter, _ profile: CostProfile) -> [Half]? {
    let goals = trip.goals.map { (x: trip.xMM($0), y: trip.yMM($0)) }
    var isGoal = [Bool](repeating: false, count: trip.count)
    for goal in trip.goals { isGoal[goal] = true }
    var estimate = [Int](repeating: -1, count: trip.count)
    func h(_ slot: Int) -> Int {
        if estimate[slot] < 0 {
            let (x, y) = (trip.xMM(slot), trip.yMM(slot))
            var nearest = Int.max
            for goal in goals { nearest = min(nearest, estimateMS(squareRoot(squaredDistance(x, y, goal.x, goal.y)))) }
            estimate[slot] = nearest
        }
        return estimate[slot]
    }
    let (index, overlay) = (trip.index, trip.overlay)
    let standard = profile.isStandard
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
        // Inlined rather than through forEachOutgoing: this loop is the whole cost of a search.
        func relax(_ half: Half) {
            guard trip.allows(half, filter, profile) else { return }
            let g2 = g + (standard ? half.cost : profile.cost(half, index.edges[half.edge]))
            if g2 < best[half.to] {
                best[half.to] = g2
                cameFrom[half.to] = half
                queue.push(g2 + h(half.to), g2, half.to)
            }
        }
        if !overlay.halves.isEmpty, let extra = overlay.halves[u] {
            for half in extra { relax(half) }
        }
        if u < index.count {
            for position in index.firstHalf[u] ..< index.firstHalf[u + 1]
            where overlay.hidden.isEmpty || !overlay.hidden.contains(index.halves[position].edge) {
                relax(index.halves[position])
            }
        }
    }
    return nil
}

/// `destination_reached`: a goal within 5 m of walked length (not cost), expanding only nodes on the origin's floor.
/// A goal counts on any floor, because a building's entrance nodes carry its floor while standing outside.
func reachesGoal(_ trip: Trip, _ filter: Filter, withinMM limit: Int = 5000) -> Bool {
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
