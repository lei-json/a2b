import CryptoKit
import MapStore

/// Where a trip starts or ends, already turned into node IDs by IOPE-1, or a GPS fix or dropped pin in map x and y.
public struct Endpoint: Sendable, Hashable {
    public enum Place: Sendable, Hashable {
        /// Equal sets except for a building, whose goal set leaves out exit-only entrances.
        case nodes(starts: [Int], goals: [Int])
        case point(x: Double, y: Double)
    }

    public var place: Place
    /// The building this endpoint was built for; otherwise the building of its node's floor is used.
    public var building: String?
    /// Set by IOPE-1, because the search reads no room table.
    public var isPrivateRoom: Bool

    public init(node: Int, isPrivateRoom: Bool = false) {
        place = .nodes(starts: [node], goals: [node])
        building = nil
        self.isPrivateRoom = isPrivateRoom
    }

    public init(x: Double, y: Double) {
        place = .point(x: x, y: y)
        building = nil
        isPrivateRoom = false
    }

    public init(starts: [Int], goals: [Int], building: String?) {
        place = .nodes(starts: Array(Set(starts)).sorted(), goals: Array(Set(goals)).sorted())
        self.building = building
        isPrivateRoom = false
    }
}

/// The trip's hard constraints. Sets become sorted arrays here, so no path depends on per-process hash order.
public struct Constraints: Sendable, Hashable {
    public var stepFree: Bool
    public var minWidthM: Double?
    public let excludedEdges: [Int]
    public let excludedVerticalLinks: [String]

    public init(stepFree: Bool = false, minWidthM: Double? = nil, excludedEdges: [Int] = [],
                excludedVerticalLinks: [String] = []) {
        self.stepFree = stepFree
        self.minWidthM = minWidthM
        self.excludedEdges = Array(Set(excludedEdges)).sorted()
        self.excludedVerticalLinks = Array(Set(excludedVerticalLinks)).sorted()
    }

    var isConstrained: Bool { stepFree || minWidthM != nil }
    var hasExclusions: Bool { !excludedEdges.isEmpty || !excludedVerticalLinks.isEmpty }
}

/// RANK-2's symbolic request: which targeted searches to run and how many penalty rounds.
public struct AlternativeRequest: Sendable, Hashable {
    public let allIndoor: Bool
    public let mostlyOutdoor: Bool
    public let excludeStairs: Bool
    public let penaltyRounds: Int

    /// Nothing for a penalty-round count outside 0 to 3, so an invalid request cannot be built.
    public init?(allIndoor: Bool = false, mostlyOutdoor: Bool = false, excludeStairs: Bool = false,
                 penaltyRounds: Int = 0) {
        guard (0...3).contains(penaltyRounds) else { return nil }
        self.allIndoor = allIndoor
        self.mostlyOutdoor = mostlyOutdoor
        self.excludeStairs = excludeStairs
        self.penaltyRounds = penaltyRounds
    }
}

public struct Path: Sendable, Hashable {
    public struct HalfEdge: Sendable, Hashable {
        public let edgeID: Int
        /// 0 for a whole edge; 1, 2, … from the from_node end of a split one.
        public let part: Int
        /// Relative to the original edge's from_node → to_node, parts included.
        public let forward: Bool
    }

    public let halfEdges: [HalfEdge]
    /// Negative for temporary nodes.
    public let nodeIDs: [Int]
    /// At standard costs, whatever profile found the path.
    public let costMS: Int
    public internal(set) var labels: [String]
    public let pathID: String
}

public struct Alternatives: Sendable, Hashable {
    /// New paths in search order.
    public let paths: [Path]
    /// Labels of searches that found the baseline itself.
    public let baselineLabels: [String]
}

public enum Relaxation: Sendable, Hashable {
    case stepFree, minWidth, both
}

public enum Outcome: Sendable, Hashable {
    case path(Path)
    case destinationReached
    case samePlace
    case privateAccessOnly
    case noRoute
    /// Every single constraint whose removal alone finds a route, or `.both` when neither works alone.
    case noRouteUnderConstraints([Relaxation])
    case blockedByExclusions
    case unresolvedEndpoint
}

/// IOPE-2's search layer: arrays in, paths out. The Route Finder operations of the same names (proposal 4.6.2) call
/// these and pass the resulting paths through IOPE-3.
public struct RouteFinder: Sendable {
    let index: RouteIndex

    public static func build(_ graph: MapGraph) -> Result<RouteFinder, RouteIndexError> {
        RouteIndex.build(graph).map(RouteFinder.init)
    }

    /// Every entrance and connector end on the building's side; exit-only entrances cannot be goals, because a user
    /// cannot open them from outside.
    public func buildingEndpoint(_ buildingID: String) -> Endpoint {
        let doors = (0..<index.count).filter {
            (index.kind[$0] == .entrance || index.kind[$0] == .connector) && index.building[$0] == buildingID
        }
        let exitOnly = Set(index.edges.filter { $0.transitionType == .entrance && $0.exitOnly }.map(\.to))
        return Endpoint(starts: doors.map { index.nodeIDs[$0] },
                        goals: doors.filter { !exitOnly.contains($0) }.map { index.nodeIDs[$0] }, building: buildingID)
    }

    public func baselineRoute(from origin: Endpoint, to destination: Endpoint, constraints: Constraints) -> Outcome {
        switch resolve(origin, destination, constraints) {
        case .outcome(let outcome): outcome
        case .trip(let trip, let context): route(trip, context, constraints, profile: .standard)
        }
    }

    /// Keeps the profile of the option the user picked, falling back to `standard` when it cannot succeed from the
    /// new origin.
    public func reroute(from origin: Endpoint, to destination: Endpoint, constraints: Constraints,
                        pickedLabels: [String]) -> Outcome {
        switch resolve(origin, destination, constraints) {
        case .outcome(let outcome): return outcome
        case .trip(let trip, let context):
            if reachesGoal(trip, Filter(constraints)) { return .destinationReached }
            let label = Self.targetedLabels.first(where: pickedLabels.contains)
            return route(trip, context, constraints, profile: label.flatMap { targetedProfile($0, context) } ?? .standard)
        }
    }

    public func walkingLeg(from origin: Int, to destination: Int, constraints: Constraints) -> Outcome {
        baselineRoute(from: Endpoint(node: origin), to: Endpoint(node: destination), constraints: constraints)
    }

    /// At most 6 searches, one after another in a fixed order, so a phone and CI always produce the same alternatives.
    public func alternativeRoutes(from origin: Endpoint, to destination: Endpoint, constraints: Constraints,
                                  baseline: Path, request: AlternativeRequest) -> Alternatives {
        guard case .trip(let trip, let context) = resolve(origin, destination, constraints), !context.samePlace else {
            return Alternatives(paths: [], baselineLabels: [])
        }
        let filter = Filter(constraints)
        var paths: [Path] = [], baselineLabels: [String] = []
        // A repeat is dropped but keeps its label on the path it repeats.
        func keep(_ path: Path) -> Bool {
            if path.pathID == baseline.pathID {
                baselineLabels += path.labels
            } else if let earlier = paths.firstIndex(where: { $0.pathID == path.pathID }) {
                paths[earlier].labels += path.labels
            } else {
                paths.append(path)
                return true
            }
            return false
        }

        let requested = [request.allIndoor && !context.floorless, request.mostlyOutdoor, request.excludeStairs]
        for (label, wanted) in zip(Self.targetedLabels, requested) where wanted {
            if let profile = targetedProfile(label, context), let halves = search(trip, filter, profile) {
                _ = keep(makePath(trip, halves, label: label))
            }
        }

        var uses = [Int](repeating: 0, count: index.edges.count)
        func count(_ edges: some Sequence<Int>) { Set(edges).forEach { uses[$0] += 1 } }
        count(baseline.halfEdges.compactMap { index.edgeOf[$0.edgeID] })
        for round in stride(from: 1, through: request.penaltyRounds, by: 1) {
            let penalty = uses.map { CostProfile.penaltyThousandths[min($0, 3)] }
            guard let profile = CostProfile(label: "penalty-\(round)", penalty: penalty),
                  let halves = search(trip, filter, profile) else { break }
            // A repeat adds no penalty, so the next round would only find the same path again.
            guard keep(makePath(trip, halves, label: profile.label)) else { break }
            count(halves.map(\.edge))
        }
        return Alternatives(paths: paths, baselineLabels: baselineLabels)
    }

    static let targetedLabels = ["all-indoor", "mostly-outdoor", "exclude-stairs"]

    func targetedProfile(_ label: String, _ context: Context) -> CostProfile? {
        switch label {
        case "all-indoor": CostProfile(label: label, excludedKinds: [.outdoor, .entranceLink])
        case "mostly-outdoor":
            CostProfile(label: label, endpointBuildings: Set([context.originBuilding, context.destinationBuilding]
                .compactMap { $0 }), surcharge: [.connector: 60000])
        case "exclude-stairs": CostProfile(label: label, excludedKinds: [.stair])
        default: nil
        }
    }

    /// The part check answers most failures without searching; the rest are diagnosed by re-running with
    /// constraints, then exclusions, dropped.
    func route(_ trip: Trip, _ context: Context, _ constraints: Constraints, profile: CostProfile) -> Outcome {
        if context.samePlace || context.destinationBuildingFor.map({ $0 == context.originBuilding }) == true {
            return .samePlace
        }
        let goalParts = Set(trip.goals.map(trip.part))
        guard trip.starts.contains(where: { goalParts.contains(trip.part($0)) }) else {
            return context.isPrivateRoom ? .privateAccessOnly : .noRoute
        }
        let filter = Filter(constraints)
        if let halves = search(trip, filter, profile) { return .path(makePath(trip, halves, label: profile.label)) }
        if profile.label != CostProfile.standard.label, let halves = search(trip, filter, .standard) {
            return .path(makePath(trip, halves, label: CostProfile.standard.label))
        }
        func finds(_ stepFree: Bool, _ minWidthM: Double?, exclusions: Bool) -> Bool {
            search(trip, Filter(stepFree: stepFree, minWidthM: minWidthM, exclusions: exclusions), .standard) != nil
        }
        if constraints.isConstrained, finds(false, nil, exclusions: true) {
            guard constraints.stepFree, let width = constraints.minWidthM else {
                return .noRouteUnderConstraints([constraints.stepFree ? .stepFree : .minWidth])
            }
            let single = [finds(false, width, exclusions: true) ? Relaxation.stepFree : nil,
                          finds(true, nil, exclusions: true) ? .minWidth : nil].compactMap { $0 }
            return .noRouteUnderConstraints(single.isEmpty ? [.both] : single)
        }
        // Exclusions are physical facts: a route through one is used only for this diagnosis, never offered.
        return constraints.hasExclusions && finds(false, nil, exclusions: false) ? .blockedByExclusions : .noRoute
    }

    struct Context {
        /// A start is a goal, or two temporary points are within 1 cm.
        let samePlace: Bool
        let originBuilding: String?
        let destinationBuilding: String?
        /// Only a building endpoint was built for a building; only then is an origin inside it `same_place`.
        let destinationBuildingFor: String?
        let isPrivateRoom: Bool
        /// A GPS fix or dropped pin, where all-indoor can never succeed.
        let floorless: Bool
    }

    enum Resolved {
        case trip(Trip, Context)
        case outcome(Outcome)
    }

    func resolve(_ origin: Endpoint, _ destination: Endpoint, _ constraints: Constraints) -> Resolved {
        // Empty when nothing is excluded, so an ordinary request never walks every edge.
        var blocked = [Bool](repeating: false, count: constraints.hasExclusions ? index.edges.count : 0)
        for edgeID in constraints.excludedEdges { index.edgeOf[edgeID].map { blocked[$0] = true } }
        let excludedLandings = Set(constraints.excludedVerticalLinks.flatMap { index.landings[$0] ?? [] })
        for (position, edge) in index.edges.enumerated()
        where !excludedLandings.isEmpty && (excludedLandings.contains(edge.from) || excludedLandings.contains(edge.to)) {
            blocked[position] = true
        }

        // A fix snaps once, under the trip's constraints; only when nothing passes does it snap ignoring them, so the
        // diagnosis can still name the cause.
        var snaps: [Snap] = []
        func slots(_ endpoint: Endpoint, starts: Bool) -> [Int]? {
            switch endpoint.place {
            case .nodes(let startIDs, let goalIDs):
                let slots = (starts ? startIDs : goalIDs).compactMap { index.slotOf[$0] }
                return slots.isEmpty || slots.count < (starts ? startIDs : goalIDs).count ? nil : slots
            case .point(let x, let y):
                let walkable = { (position: Int) in
                    let edge = index.edges[position]
                    return (!constraints.stepFree || edge.stepFree) && !(blocked.isEmpty ? false : blocked[position])
                        && !(constraints.minWidthM.map { limit in edge.minClearWidthM.map { $0 < limit } ?? false } ?? false)
                }
                guard let found = snap(index, x: x, y: y, walkable: walkable) ?? snap(index, x: x, y: y, walkable: { _ in true })
                else { return nil }
                let edge = index.edges[found.edge]
                let (px, py) = (millimetres(found.x), millimetres(found.y))
                if let end = [edge.from, edge.to].first(where: {
                    squaredDistance(px, py, index.xMM[$0], index.yMM[$0]) <= 100
                }) { return [end] }
                snaps.append(found)
                return [index.count + snaps.count - 1]
            }
        }
        guard let starts = slots(origin, starts: true), let goals = slots(destination, starts: false) else {
            return .outcome(.unresolvedEndpoint)
        }
        // Settled after the reroute's arrival check, so a new origin that is itself a goal is `destination_reached`.
        let samePlace = starts.contains(where: goals.contains)
            || snaps.count == 2 && squaredDistance(millimetres(snaps[0].x), millimetres(snaps[0].y),
                                                   millimetres(snaps[1].x), millimetres(snaps[1].y)) <= 100

        // A user standing on an excluded landing can still step off it into the corridor.
        for (position, edge) in index.edges.enumerated()
        where !blocked.isEmpty && edge.kind == .transition && starts.contains(edge.to) {
            blocked[position] = false
        }
        func building(_ endpoint: Endpoint, _ slots: [Int]) -> String? {
            endpoint.building ?? slots.first.flatMap { $0 < index.count ? index.building[$0] : nil }
        }
        func floorless(_ slots: [Int]) -> Bool { slots.allSatisfy { $0 >= index.count || index.floorID[$0] == nil } }
        return .trip(
            Trip(index: index, overlay: makeOverlay(index, snaps), starts: starts, goals: goals, blocked: blocked),
            Context(samePlace: samePlace, originBuilding: building(origin, starts),
                    destinationBuilding: building(destination, goals), destinationBuildingFor: destination.building,
                    isPrivateRoom: origin.isPrivateRoom || destination.isPrivateRoom,
                    floorless: floorless(starts) || floorless(goals)))
    }

    func makePath(_ trip: Trip, _ halves: [Half], label: String) -> Path {
        let steps = halves.map { Path.HalfEdge(edgeID: index.edges[$0.edge].edgeID, part: $0.part, forward: $0.forward) }
        let slots = [halves[0].from] + halves.map(\.to)
        func temporary(_ slot: Int) -> [String] {
            guard slot >= index.count else { return [] }
            let point = trip.overlay.points[slot - index.count]
            return ["T \(decimetres(point.x)) \(decimetres(point.y))"]
        }
        let lines = [index.checksum] + temporary(slots[0])
            + steps.map { "\($0.edgeID) \($0.part) \($0.forward ? "f" : "b")" } + temporary(slots[slots.count - 1])
        let digest = SHA256.hash(data: Array(lines.map { $0 + "\n" }.joined().utf8))
        return Path(halfEdges: steps, nodeIDs: slots.map(trip.nodeID), costMS: halves.map(\.cost).reduce(0, +),
                    labels: [label], pathID: digest.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined())
    }
}

extension Filter {
    init(_ constraints: Constraints) {
        self.init(stepFree: constraints.stepFree, minWidthM: constraints.minWidthM, exclusions: true)
    }
}
