import CryptoKit
import MapStore

/// Where a trip starts or ends, already turned into node IDs by IOPE-1, or a GPS fix or dropped pin in map x and y.
public struct Endpoint: Sendable, Hashable, Codable {
    public enum Place: Sendable, Hashable, Codable {
        /// Equal sets except for a building, whose goal set leaves out exit-only entrances.
        case nodes(starts: [Int], goals: [Int])
        case point(x: Double, y: Double)
    }

    /// IOPE-1 retains its coverage limit through later searches; nil preserves existing routing callers.
    public let maxSnapDistanceM: Double?
    public let place: Place
    /// The building this endpoint was built for; otherwise the building of its node's floor is used.
    public let building: String?
    /// Set by IOPE-1, because the search reads no room table.
    public let isPrivateRoom: Bool
    /// Retained with a selected entrance so later searches recheck its doorway without choosing another door.
    public let entranceEdgeID: Int?

    public init(node: Int, isPrivateRoom: Bool = false, building: String? = nil, entranceEdgeID: Int? = nil) {
        maxSnapDistanceM = nil
        place = .nodes(starts: [node], goals: [node])
        self.building = building
        self.entranceEdgeID = entranceEdgeID
        self.isPrivateRoom = isPrivateRoom
    }

    public init(x: Double, y: Double, maxSnapDistanceM: Double? = nil) {
        self.maxSnapDistanceM = maxSnapDistanceM
        place = .point(x: x, y: y)
        building = nil
        isPrivateRoom = false
        entranceEdgeID = nil
    }

    public init(starts: [Int], goals: [Int], building: String?, isPrivateRoom: Bool = false) {
        maxSnapDistanceM = nil
        place = .nodes(starts: Array(Set(starts)).sorted(), goals: Array(Set(goals)).sorted())
        self.building = building
        self.isPrivateRoom = isPrivateRoom
        entranceEdgeID = nil
    }
}

/// The trip's hard constraints. Sets become sorted arrays here, so no path depends on per-process hash order.
public struct Constraints: Sendable, Hashable, Codable {
    public let stepFree: Bool
    public let minWidthM: Double?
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

/// Named apart from SwiftUI's `Path`; the module's own name cannot qualify it, because the module is RouteFinder.
public struct RoutePath: Sendable, Hashable, Codable {
    public struct HalfEdge: Sendable, Hashable, Codable {
        public let edgeID: Int
        /// 0 for a whole edge; 1, 2, … from the from_node end of a split one.
        public let part: Int
        /// Relative to the original edge's from_node → to_node, parts included.
        public let forward: Bool
    }

    /// Where the walk starts, including any outdoor snap, for drawing it.
    public let originPoint: MapPoint
    /// The actual route endpoint, including any outdoor snap, retained for NAV-6 planning.
    public let destinationPoint: MapPoint
    public let halfEdges: [HalfEdge]
    /// Negative for temporary nodes.
    public let nodeIDs: [Int]
    /// At standard costs, whatever profile found the path.
    public let costMS: Int
    public let metrics: RouteMetrics
    let segmentLengthsMM: [Int]
    let segmentTimesMS: [Int]
    public internal(set) var labels: [SearchLabel]
    public let pathID: String
}

/// Path metrics recomputed from standard edge costs, independent of the search profile that found the path.
public struct RouteMetrics: Sendable, Hashable, Codable {
    public let timeMS: Int
    public let distanceMM: Int
    public let outdoorTimeMS: Int
    public let floorChanges: Int
    /// Flights walked; `RouteCandidate` scores these, separately from floor changes.
    public let stairs: Int
    /// Rides: consecutive elevator edges are one, because the search may stop at floors where costs tie.
    public let elevators: Int
    public let connectors: Int
    public let buildings: [String]
}

public struct Alternatives: Sendable, Hashable {
    /// New paths in search order.
    public let paths: [RoutePath]
    /// Labels of searches that found the baseline itself.
    public let baselineLabels: [SearchLabel]
}

public enum Relaxation: Sendable, Hashable, Codable {
    case stepFree, minWidth, both
}

public enum Outcome: Sendable, Hashable {
    case path(RoutePath)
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
/// these and pass the resulting paths through IOPE-3. Not named RouteFinder, because a type sharing the module's name
/// makes `RouteFinder.RoutePath` unreachable from files that also import SwiftUI.
public struct RouteSearch: Sendable {
    let index: RouteIndex
    /// Instructions and route records read what the index leaves out: names, bearings and the room directory.
    let graph: MapGraph

    public static func build(_ graph: MapGraph) -> Result<RouteSearch, RouteIndexError> {
        RouteIndex.build(graph).map { RouteSearch(index: $0, graph: graph) }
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

    /// Entrance nodes are outside the door; eligibility must also inspect the crossing into the building.
    func eligibleEntrance(_ position: Int, building: String, filter: Filter) -> Bool {
        let edge = index.edges[position]
        return edge.transitionType == .entrance && index.kind[edge.to] == .entrance
            && index.building[edge.to] == building && edge.isPublic && !edge.exitOnly
            && filter.passes(edge, at: position)
    }

    func isInside(_ origin: Endpoint, building: String, constraints: Constraints, originLocation: Location? = nil) -> Bool {
        let filter = Filter(stepFree: constraints.stepFree, minWidthM: constraints.minWidthM,
                            blocked: exclusionMask(constraints))
        guard case .slots(let slots) = originLocation ?? locate(origin, starts: true, filter) else { return false }
        return !slots.isEmpty && slots.allSatisfy {
            index.building[$0] == building && index.kind[$0] != .entrance
        }
    }

    func entranceDestination(from origin: Endpoint, building: String, constraints: Constraints,
                             originLocation: Location? = nil) -> Endpoint? {
        let filter = Filter(stepFree: constraints.stepFree, minWidthM: constraints.minWidthM,
                            blocked: exclusionMask(constraints))
        let doors = index.edges.indices.filter { eligibleEntrance($0, building: building, filter: filter) }
        let destination = Endpoint(starts: doors.map { index.nodeIDs[index.edges[$0].to] },
                                   goals: doors.map { index.nodeIDs[index.edges[$0].to] }, building: nil)
        guard case .trip(let trip, _) = resolve(origin, destination, constraints, originLocation: originLocation),
              let halves = search(trip, trip.filter, .standard, shortestDistance: true),
              let goal = halves.last?.to,
              let door = doors.first(where: { index.edges[$0].to == goal }) else {
            // An origin already at an eligible outside entrance needs no walking search.
            guard case .slots(let starts) = originLocation ?? locate(origin, starts: true, filter),
                  let door = doors.first(where: { starts.contains(index.edges[$0].to) }) else { return nil }
            return Endpoint(node: index.nodeIDs[index.edges[door].to], building: building,
                            entranceEdgeID: index.edges[door].edgeID)
        }
        return Endpoint(node: index.nodeIDs[goal], building: building, entranceEdgeID: index.edges[door].edgeID)
    }

    public func baselineRoute(from origin: Endpoint, to destination: Endpoint, constraints: Constraints) -> Outcome {
        switch resolve(origin, destination, constraints) {
        case .outcome(let outcome): outcome
        case .trip(let trip, let context): route(trip, context, constraints, profile: .standard)
        }
    }

    /// Keeps the profile of the option the user picked, falling back to `standard` when it cannot succeed from the
    /// new origin. Every `same_place` case reports destinationReached: already at a goal, or already inside the
    /// destination building. NAV-6 still owns arrival validation. Internal, because only `NavigationSession` may ask for
    /// a reroute. `spanTravel` is the direction of travel, by edge ID, on the excluded edges the user was walking when
    /// they reported them.
    func reroute(from origin: Endpoint, to destination: Endpoint, constraints: Constraints,
                 pickedLabels: [SearchLabel], spanTravel: [Int: Bool] = [:], originLocation: Location? = nil) -> Outcome {
        switch resolve(origin, destination, constraints, spanTravel: spanTravel, originLocation: originLocation) {
        case .outcome(.samePlace): return .destinationReached
        case .outcome(let outcome): return outcome
        case .trip(let trip, let context):
            if reachesGoal(trip) { return .destinationReached }
            // All-indoor can't apply from outdoors, but that shouldn't cost the user their other preference. A path can
            // carry several labels, and all-indoor alone would take stairs that exclude-stairs was picked to avoid.
            let wanted = SearchLabel.targeted.filter {
                pickedLabels.contains($0) && !($0 == .allIndoor && context.originBuilding == nil)
            }
            let profile = wanted.contains(.allIndoor) && wanted.contains(.excludeStairs)
                ? CostProfile(label: .allIndoor, excludedKinds: [.stair], excludesOutdoorExposure: true)
                : CostProfile(wanted.first ?? .standard, originBuilding: context.originBuilding,
                              destinationBuilding: context.destinationBuilding)
            return route(trip, context, constraints, profile: profile)
        }
    }

    public func walkingLeg(from origin: Int, to destination: Int, constraints: Constraints) -> Outcome {
        baselineRoute(from: Endpoint(node: origin), to: Endpoint(node: destination), constraints: constraints)
    }

    /// At most 6 searches, one after another in a fixed order, so a phone and CI always produce the same alternatives.
    /// A request the baseline could not route has no alternatives either.
    public func alternativeRoutes(from origin: Endpoint, to destination: Endpoint, constraints: Constraints,
                                  baseline: RoutePath, request: AlternativeRequest,
                                  deadline: ContinuousClock.Instant? = nil) -> Alternatives {
        guard case .trip(let trip, let context) = resolve(origin, destination, constraints) else {
            return Alternatives(paths: [], baselineLabels: [])
        }
        var paths: [RoutePath] = [], baselineLabels: [SearchLabel] = []
        // A repeat is dropped but keeps its label on the path it repeats.
        func keep(_ path: RoutePath) -> Bool {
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

        let requested = [request.allIndoor, request.excludeStairs, request.mostlyOutdoor]
        // Between searches is the only place ranking's budget can stop this: one search isn't interruptible, and is short.
        func isStopped() -> Bool { Task.isCancelled || deadline.map { ContinuousClock.now >= $0 } ?? false }
        for (label, wanted) in zip(SearchLabel.targeted, requested) where wanted && !isStopped() {
            let profile = CostProfile(label, originBuilding: context.originBuilding,
                                      destinationBuilding: context.destinationBuilding)
            if let halves = search(trip, trip.filter, profile) { _ = keep(makePath(trip, halves, label: label)) }
        }

        var uses = [Int](repeating: 0, count: index.edges.count)
        func count(_ edges: some Sequence<Int>) { Set(edges).forEach { uses[$0] += 1 } }
        count(baseline.halfEdges.compactMap { index.edgeOf[$0.edgeID] })
        for round in stride(from: 1, through: request.penaltyRounds, by: 1) {
            let profile = CostProfile(label: .penalty(round),
                                      penalty: uses.map { CostProfile.penaltyThousandths[min($0, 3)] })
            // Penalties never remove an edge, so a round finds a path whenever the baseline exists.
            guard !isStopped(), let halves = search(trip, trip.filter, profile),
                  // A repeat adds no penalty, so the next round would only find the same path again.
                  keep(makePath(trip, halves, label: profile.label)) else { break }
            count(halves.map(\.edge))
        }
        return Alternatives(paths: paths, baselineLabels: baselineLabels)
    }

    /// The component check answers most failures without searching; the rest are diagnosed by re-running with
    /// constraints, then exclusions, relaxed.
    func route(_ trip: Trip, _ context: Context, _ constraints: Constraints, profile: CostProfile) -> Outcome {
        let goalComponents = Set(trip.goals.map(trip.component))
        guard trip.starts.contains(where: { goalComponents.contains(trip.component($0)) }) else {
            return context.isPrivateRoom ? .privateAccessOnly : .noRoute
        }
        if let halves = search(trip, trip.filter, profile) { return .path(makePath(trip, halves, label: profile.label)) }
        if profile.label != .standard, let halves = search(trip, trip.filter, .standard) {
            return .path(makePath(trip, halves, label: .standard))
        }
        // Last resort, so someone at a span's boundary with a clean route isn't sent back through the blockage just
        // because that is cheaper. Before the diagnosis, so `blockedByExclusions` means this was tried too.
        if let spanFilter = trip.spanFilter, let halves = search(trip, spanFilter, .standard) {
            return .path(makePath(trip, halves, label: .standard))
        }
        // With the span halves, so a relaxation named here finds the route it promises.
        let hardRules = trip.spanFilter ?? trip.filter
        func finds(_ filter: Filter) -> Bool { search(trip, filter, .standard) != nil }
        if constraints.isConstrained, finds(hardRules.relaxing(stepFree: true, minWidth: true)) {
            guard constraints.stepFree, constraints.minWidthM != nil else {
                return .noRouteUnderConstraints([constraints.stepFree ? .stepFree : .minWidth])
            }
            let single = [finds(hardRules.relaxing(stepFree: true)) ? Relaxation.stepFree : nil,
                          finds(hardRules.relaxing(minWidth: true)) ? .minWidth : nil].compactMap { $0 }
            return .noRouteUnderConstraints(single.isEmpty ? [.both] : single)
        }
        // Exclusions are physical facts: a route through one is used only for this diagnosis, never offered.
        return constraints.hasExclusions && finds(hardRules.relaxing(stepFree: true, minWidth: true, exclusions: true))
            ? .blockedByExclusions : .noRoute
    }

    struct Context {
        let originBuilding: String?
        let destinationBuilding: String?
        let isPrivateRoom: Bool
    }

    enum Resolved {
        case trip(Trip, Context)
        case outcome(Outcome)
    }

    /// Where an endpoint is before temporary slots are numbered: map slots, or a snapped point.
    enum Location {
        case slots([Int])
        case snap(Snap)
    }

    /// Use the same point for deviation distance and the search, including snaps that land on existing nodes.
    func point(at location: Location) -> MapPoint? {
        switch location {
        case .snap(let snap): MapPoint(x: snap.x, y: snap.y)
        case .slots(let slots):
            slots.first.map { MapPoint(x: Double(index.xMM[$0]) / 1000, y: Double(index.yMM[$0]) / 1000) }
        }
    }

    /// Turns a request into slots and rules, and settles every answer that needs no search: `unresolved_endpoint` and
    /// all three `same_place` cases.
    func resolve(_ origin: Endpoint, _ destination: Endpoint, _ constraints: Constraints,
                 spanTravel: [Int: Bool] = [:], originLocation: Location? = nil) -> Resolved {
        let excluded = exclusionMask(constraints)
        let snapFilter = Filter(stepFree: constraints.stepFree, minWidthM: constraints.minWidthM, blocked: excluded)
        guard let originAt = originLocation ?? locate(origin, starts: true, snapFilter),
              let destinationAt = locate(destination, starts: false, snapFilter) else {
            return .outcome(.unresolvedEndpoint)
        }
        // Temporary nodes are numbered in creation order, origin first (4.8.15).
        let snaps = [originAt, destinationAt].compactMap { if case .snap(let snap) = $0 { snap } else { nil } }
        var nextTemporary = index.count
        func slots(_ location: Location) -> [Int] {
            switch location {
            case .slots(let slots): return slots
            case .snap:
                defer { nextTemporary += 1 }
                return [nextTemporary]
            }
        }
        let (starts, goals) = (slots(originAt), slots(destinationAt))

        func building(_ endpoint: Endpoint, _ slots: [Int]) -> String? {
            endpoint.building ?? slots.first.flatMap { $0 < index.count ? index.building[$0] : nil }
        }
        let originBuilding = building(origin, starts)
        let pointsCoincide = snaps.count == 2 && squaredDistance(millimetres(snaps[0].x), millimetres(snaps[0].y),
                                                                 millimetres(snaps[1].x), millimetres(snaps[1].y)) <= 100
        // Only a building endpoint was built for a building; only then is an origin inside it already there.
        let insideDestination = destination.building.map {
            destination.entranceEdgeID == nil ? originBuilding == $0
                : isInside(origin, building: $0, constraints: constraints, originLocation: originAt)
        } ?? false
        if insideDestination { return .outcome(.samePlace) }
        if let doorID = destination.entranceEdgeID {
            guard let position = index.edgeOf[doorID], let building = destination.building,
                  eligibleEntrance(position, building: building, filter: snapFilter),
                  goals == [index.edges[position].to] else { return .outcome(.unresolvedEndpoint) }
        }
        if starts.contains(where: goals.contains) || pointsCoincide { return .outcome(.samePlace) }

        let filter = Filter(stepFree: constraints.stepFree, minWidthM: constraints.minWidthM,
                            blocked: steppingOff(excluded, from: starts))
        let trip = Trip(index: index, overlay: makeOverlay(index, snaps), starts: starts, goals: goals, filter: filter)
        let halves = spanHalves(trip, spanTravel)
        var spanFilter = filter
        spanFilter.spanHalves = halves
        return .trip(
            halves.isEmpty ? trip : Trip(index: index, overlay: trip.overlay, starts: starts, goals: goals,
                                         filter: filter, spanFilter: spanFilter),
            Context(originBuilding: originBuilding, destinationBuilding: building(destination, goals),
                    isPrivateRoom: origin.isPrivateRoom || destination.isPrivateRoom))
    }

    /// Corridors are cut at every attach node, so excluding a span usually traps its room doors, and a GPS origin on a
    /// blocked edge looks trapped too. The blockage could be anywhere in the span, but the way the user came is known
    /// to be passable, so against the recorded direction an excluded edge opens only from the origin back to where the
    /// span began. Walking only from the origin means a route from elsewhere can't enter the span and cross it. A room
    /// starts by crossing its spur, which is never excluded.
    func spanHalves(_ trip: Trip, _ spanTravel: [Int: Bool]) -> Set<Half> {
        guard !spanTravel.isEmpty, !trip.filter.blocked.isEmpty else { return [] }
        var seen = Set(trip.starts)
        for start in trip.starts where start < index.count && index.kind[start] == .room {
            index.outgoing(start).forEach { seen.insert($0.to) }
        }
        var open: Set<Half> = []
        var pending = Array(seen)
        while let slot = pending.popLast() {
            trip.forEachOutgoing(slot) { half in
                guard trip.filter.blocked[half.edge], let forward = spanTravel[index.edges[half.edge].edgeID],
                      half.forward != forward else { return }
                open.insert(half)
                if seen.insert(half.to).inserted { pending.append(half.to) }
            }
        }
        return open
    }

    /// A selected entrance stays fixed through rerouting unless that door itself is reported blocked. Then the user still
    /// wants into the building, so the nearest other door takes over. With none reachable the door stays the goal, without
    /// the entrance check that would refuse it: the route ends outside the door and never needs to cross it.
    func reroutingEntrance(_ destination: Endpoint, from origin: Endpoint, constraints: Constraints,
                          originLocation: Location? = nil) -> Endpoint {
        guard let door = destination.entranceEdgeID, constraints.excludedEdges.contains(door),
              let building = destination.building, case .nodes(_, let goals) = destination.place, let goal = goals.first,
              !isInside(origin, building: building, constraints: constraints, originLocation: originLocation) else { return destination }
        // No building on the fallback: an entrance node carries its building's floor while standing outside, and `resolve`
        // would read a building endpoint as already there. The check above has already answered that.
        return entranceDestination(from: origin, building: building, constraints: constraints,
                                   originLocation: originLocation) ?? Endpoint(node: goal)
    }

    /// Whether reporting this destination's door could change the route, before any origin is known.
    func hasOtherEntrance(_ destination: Endpoint, constraints: Constraints) -> Bool {
        guard let building = destination.building, destination.entranceEdgeID != nil else { return false }
        let filter = Filter(stepFree: constraints.stepFree, minWidthM: constraints.minWidthM,
                            blocked: exclusionMask(constraints))
        return index.edges.indices.contains { eligibleEntrance($0, building: building, filter: filter) }
    }

    func nodePoint(_ endpoint: Endpoint) -> MapPoint? {
        guard case .nodes(_, let goals) = endpoint.place, let slot = goals.first.flatMap({ index.slotOf[$0] }) else { return nil }
        return MapPoint(x: Double(index.xMM[slot]) / 1000, y: Double(index.yMM[slot]) / 1000)
    }

    /// Ranking already applies these rules; a stale or mismatched result must not get past a hard rule by being selected.
    func meetsConstraints(_ path: RoutePath, _ constraints: Constraints) -> Bool {
        let filter = Filter(stepFree: constraints.stepFree, minWidthM: constraints.minWidthM, blocked: [])
        return path.halfEdges.allSatisfy { half in
            index.edgeOf[half.edgeID].map { filter.meetsConstraints(index.edges[$0]) } ?? false
        }
    }

    /// Callers needn't know the difference between kinds, so a report expands by what each edge is. Unknown IDs throw,
    /// because `exclusionMask` silently ignores them. A vertical link comes back whole, since excluding one flight of
    /// an elevator just rides it via another stop at the same cost.
    func expand(_ report: NavigationSession.UnavailableReport) throws(NavigationSession.SessionError) -> Constraints {
        func edgeIDs(ofReference reference: String) -> [Int] {
            index.refOf.indices.filter { index.refOf[$0] == reference }.map { index.edges[$0].edgeID }
        }
        switch report {
        case .reference(let reference):
            if index.landings[reference] != nil { return Constraints(excludedVerticalLinks: [reference]) }
            let edges = edgeIDs(ofReference: reference)
            guard !edges.isEmpty else { throw .unknownElement }
            return Constraints(excludedEdges: edges)
        case .edges(let edgeIDsReported):
            var edges: [Int] = [], links: [String] = []
            for edgeID in edgeIDsReported {
                guard let position = index.edgeOf[edgeID] else { throw .unknownElement }
                let (edge, reference) = (index.edges[position], index.refOf[position])
                switch (edge.kind, edge.transitionType) {
                case (.spur, _): continue
                case (.stair, _), (.elevator, _), (.ramp, _), (_, .stair), (_, .elevator), (_, .ramp):
                    if let reference, index.landings[reference] != nil { links.append(reference) } else { edges.append(edgeID) }
                case (.connector, _), (_, .connector):
                    edges += reference.map(edgeIDs(ofReference:)) ?? [edgeID]
                default: edges.append(edgeID)
                }
            }
            guard !edges.isEmpty || !links.isEmpty else { throw .emptyReport }
            return Constraints(excludedEdges: edges, excludedVerticalLinks: links)
        }
    }

    /// The inside node is the `from` end of an entrance's transition edge.
    func entranceInsideNode(_ entranceID: String) throws(NavigationSession.SessionError) -> Int {
        let named = index.refOf.indices.filter { index.refOf[$0] == entranceID }.map { index.edges[$0] }
        guard !named.isEmpty || index.landings[entranceID] != nil else { throw .unknownElement }
        guard let door = named.first(where: { $0.transitionType == .entrance }) else { throw .notAnEntrance }
        guard !door.exitOnly else { throw .exitOnlyEntrance }
        return index.nodeIDs[door.from]
    }

    /// True when the path touches what `element` excludes.
    func uses(_ path: RoutePath, _ element: Constraints) -> Bool {
        let excluded = exclusionMask(element)
        return !excluded.isEmpty && path.halfEdges.contains { half in index.edgeOf[half.edgeID].map { excluded[$0] } ?? false }
    }

    /// Which way the path walks each individually reported edge. Vertical links and connectors get no direction, so
    /// nobody is ever walked out through a reported elevator, stair, ramp or connector.
    func travelDirections(on path: RoutePath, _ reported: Constraints) -> [Int: Bool] {
        let excluded = Set(reported.excludedEdges)
        var directions: [Int: Bool] = [:]
        for half in path.halfEdges where excluded.contains(half.edgeID) && directions[half.edgeID] == nil {
            guard let edge = index.edgeOf[half.edgeID].map({ index.edges[$0] }) else { continue }
            switch (edge.kind, edge.transitionType) {
            case (.corridor, _), (.lobby, _), (.outdoor, _), (.entranceLink, _), (_, .entrance):
                directions[half.edgeID] = half.forward
            default: break
            }
        }
        return directions
    }

    /// Excluded edges and every edge touching a landing of an excluded vertical link. Empty when nothing is excluded,
    /// so an ordinary request never walks every edge.
    func exclusionMask(_ constraints: Constraints) -> [Bool] {
        guard constraints.hasExclusions else { return [] }
        var blocked = [Bool](repeating: false, count: index.edges.count)
        for edgeID in constraints.excludedEdges { index.edgeOf[edgeID].map { blocked[$0] = true } }
        let landings = Set(constraints.excludedVerticalLinks.flatMap { index.landings[$0] ?? [] })
        if !landings.isEmpty {
            for (position, edge) in index.edges.enumerated() where landings.contains(edge.from) || landings.contains(edge.to) {
                blocked[position] = true
            }
        }
        return blocked
    }

    /// A user standing on an excluded landing can still step off it into the corridor. Landings only: a building
    /// origin's starts include its doors, and an excluded door must stay excluded.
    func steppingOff(_ excluded: [Bool], from starts: [Int]) -> [Bool] {
        guard !excluded.isEmpty else { return [] }
        var blocked = excluded
        for start in starts where start < index.count && index.kind[start] == .vertical {
            for half in index.outgoing(start) where index.edges[half.edge].kind == .transition {
                blocked[half.edge] = false
            }
        }
        return blocked
    }

    /// A fix snaps under the trip's constraints; only when nothing passes does it snap ignoring them, so the diagnosis
    /// can still name the cause. A snap within 1 cm of an end node uses that node.
    func locate(_ endpoint: Endpoint, starts: Bool, _ filter: Filter) -> Location? {
        switch endpoint.place {
        case .nodes(let startIDs, let goalIDs):
            let ids = starts ? startIDs : goalIDs
            let slots = ids.compactMap { index.slotOf[$0] }
            return slots.isEmpty || slots.count < ids.count ? nil : .slots(slots)
        case .point(let x, let y):
            guard x.isFinite, y.isFinite else { return nil }
            guard let found = snap(index, x: x, y: y, maxDistanceM: endpoint.maxSnapDistanceM,
                                   walkable: { filter.passes(index.edges[$0], at: $0) })
                ?? snap(index, x: x, y: y, maxDistanceM: endpoint.maxSnapDistanceM, walkable: { _ in true }) else {
                return nil
            }
            let edge = index.edges[found.edge]
            let (px, py) = (millimetres(found.x), millimetres(found.y))
            return [edge.from, edge.to].first { squaredDistance(px, py, index.xMM[$0], index.yMM[$0]) <= 100 }
                .map { .slots([$0]) } ?? .snap(found)
        }
    }

    /// `resolve` has already answered `same_place`, so a found path always has at least one half-edge.
    func makePath(_ trip: Trip, _ halves: [Half], label: SearchLabel) -> RoutePath {
        precondition(!halves.isEmpty, "an empty path means a start is a goal, which resolve answers as same_place")
        let steps = halves.map {
            RoutePath.HalfEdge(edgeID: index.edges[$0.edge].edgeID, part: $0.part, forward: $0.forward)
        }
        let slots = [halves[0].from] + halves.map(\.to)
        func temporary(_ slot: Int) -> [String] {
            guard slot >= index.count else { return [] }
            let point = trip.overlay.points[slot - index.count]
            return ["T \(decimetres(point.x)) \(decimetres(point.y))"]
        }
        let lines = [index.checksum] + temporary(slots[0])
            + steps.map { "\($0.edgeID) \($0.part) \($0.forward ? "f" : "b")" } + temporary(slots[slots.count - 1])
        let digest = SHA256.hash(data: Array(lines.map { $0 + "\n" }.joined().utf8))
        var buildings: [String] = []
        func visit(_ slot: Int) {
            guard slot < index.count, let building = index.building[slot], buildings.last != building else { return }
            buildings.append(building)
        }
        visit(halves[0].from)
        for half in halves { visit(half.to) }
        let kinds = halves.map { index.edges[$0.edge].kind }
        let metrics = RouteMetrics(
            timeMS: halves.reduce(0) { $0 + $1.cost },
            distanceMM: halves.reduce(0) { $0 + $1.lengthMM },
            outdoorTimeMS: halves.reduce(0) { total, half in
                let edge = index.edges[half.edge]
                return total + ((edge.kind == .outdoor || edge.kind == .entranceLink) && !edge.covered ? half.cost : 0)
            },
            floorChanges: halves.reduce(0) { total, half in
                let kind = index.edges[half.edge].kind
                return total + (kind == .stair || kind == .elevator ? 1 : 0)
            },
            stairs: kinds.count { $0 == .stair },
            elevators: kinds.indices.count { kinds[$0] == .elevator && ($0 == 0 || kinds[$0 - 1] != .elevator) },
            connectors: kinds.count { $0 == .connector },
            buildings: buildings)
        let goal = halves[halves.count - 1].to
        let destinationPoint = MapPoint(x: Double(trip.xMM(goal)) / 1000, y: Double(trip.yMM(goal)) / 1000)
        let originPoint = MapPoint(x: Double(trip.xMM(slots[0])) / 1000, y: Double(trip.yMM(slots[0])) / 1000)
        return RoutePath(originPoint: originPoint, destinationPoint: destinationPoint, halfEdges: steps, nodeIDs: slots.map(trip.nodeID), costMS: metrics.timeMS,
                         metrics: metrics, segmentLengthsMM: halves.map(\.lengthMM), segmentTimesMS: halves.map(\.cost), labels: [label],
                         pathID: hexDigits(digest))
    }
}
