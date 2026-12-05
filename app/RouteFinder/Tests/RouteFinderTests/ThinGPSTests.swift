import Foundation
import MapStore
@testable import RouteFinder
import Testing

private let gps = NavigationSession.Positioning(outdoor: true, indoor: false)
private let east = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: 276498, y: 4685981, maxSnapDistanceM: 20), room: nil)
private let start = Date(timeIntervalSinceReferenceDate: 1000)

private func trip(to roomID: String = "DOW-2114") throws -> (NavigationSession, MapGraph, RouteSearch) {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let room = try #require(graph.directory.rooms.first { $0.roomID == roomID })
    let destination = ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: room.nodeID), room: room)
    return (try NavigationSession.plan(origin: east, destination: destination, constraints: none, positioning: gps,
                                       search: search, now: start).get(), graph, search)
}

@Test func aWalkTracksAndAdvancesOutdoorStepsThenWaitsAtTheDoor() throws {
    var (session, _, _) = try trip()
    try session.start()
    let walk = session.activeRoute.simulatedWalk(startingAt: start)
    #expect(walk.count > 100)
    #expect(session.state == .started)
    var seen = [session.stepIndex]
    for fix in walk {
        try session.receive(fix, receivedAt: fix.sampledAt)
        if seen.last != session.stepIndex { seen.append(session.stepIndex) }
    }
    let outdoor = session.activeRoute.legs[0]
    #expect(session.state == .tracking)
    #expect(seen == seen.sorted())
    // Every outdoor step is reached, and walking up to the door doesn't switch legs.
    #expect(seen.first == 0 && Set(seen).isSuperset(of: Set(outdoor.instructions.dropFirst())))
    #expect(session.stepIndex == outdoor.instructions.upperBound - 1)
    #expect(session.leg == .outdoor(positioningEnabled: true))
    try session.advanceLeg(to: .indoor)
    #expect(session.currentInstruction.kind == .enterBuilding)
    #expect(session.state == .started)
    #expect(!session.positioningRuns)
    // GPS indoors is out of scope: the same fixes now change nothing.
    let inside = session.stepIndex
    for fix in walk.suffix(5) { try session.receive(fix, receivedAt: fix.sampledAt) }
    #expect(session.stepIndex == inside && session.state == .started)
}

@Test func badFixesNeitherTrackNorAdvance() throws {
    var (session, _, _) = try trip()
    try session.start()
    let walk = session.activeRoute.simulatedWalk(startingAt: start, accuracyM: 50)
    for fix in walk { try session.receive(fix, receivedAt: fix.sampledAt) }
    #expect(session.state == .started && session.stepIndex == 0)
    let far = LocationFix(point: MapPoint(x: 276498 + 500, y: 4685981), accuracyM: 5, sampledAt: start)
    try session.receive(far, receivedAt: start)
    #expect(session.state == .started && session.stepIndex == 0)
}

@Test func gpsArrivesAtAnOutdoorDestinationThroughTheSameEntry() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let goal = try #require(graph.edges.first { $0.kind == .outdoor && $0.lengthM > 80 }?.toNode)
    var session = try NavigationSession.plan(origin: east, destination: ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(node: goal), room: nil),
                                             constraints: none, positioning: gps, search: search, now: start).get()
    try session.start()
    let walk = session.activeRoute.simulatedWalk(startingAt: start)
    let last = try #require(walk.last)
    for fix in walk { try session.receive(fix, receivedAt: fix.sampledAt) }
    for second in 1...6 {
        let at = last.sampledAt.addingTimeInterval(Double(second))
        try session.receive(LocationFix(point: session.destinationPoint, accuracyM: 5, sampledAt: at), receivedAt: at)
    }
    #expect(session.state == .arrived)
    #expect(session.events.contains { $0.trigger == .arrivalRule })
}

@Test func manualRerouteFromHereUsesALiveFix() throws {
    var (session, graph, search) = try trip()
    try session.start()
    let resolver = EndpointResolver(graph: graph, search: search)
    let fix = try #require(session.activeRoute.simulatedWalk(startingAt: start).dropFirst(50).first)
    try session.receive(fix, receivedAt: fix.sampledAt)
    guard case .resolved(let origin) = resolver.resolve(fix: fix) else { Issue.record("expected an outdoor point"); return }
    guard case .switched = try session.rerouteFromHere(origin: origin, now: start, search: search) else { Issue.record("expected a switch"); return }
    #expect(session.stepIndex == 1)
    #expect(session.state == .tracking)
}

@Test func anInaccurateFixCannotStartATrip() throws {
    let (_, graph, search) = try trip()
    let resolver = EndpointResolver(graph: graph, search: search)
    let fix = LocationFix(point: MapPoint(x: 276498, y: 4685981), accuracyM: 25, sampledAt: start)
    #expect(resolver.resolve(fix: fix) == .unresolved(.inaccurateFix))
}

/// `--log-walk` writes fixes as JSON, which `walk_to_gpx.py` turns into a GPX route.
@Test func aWalkSurvivesJSON() throws {
    let (session, _, _) = try trip()
    let walk = Array(session.activeRoute.simulatedWalk(startingAt: start).prefix(5))
    let data = try JSONEncoder().encode(walk)
    #expect(try JSONDecoder().decode([LocationFix].self, from: data) == walk)
}

// The usual outdoor route runs along y = 0. A side path goes north, with a branch parallel to the route at y = 20.
private func deviationTrip(disconnected: Bool = false, throughBuilding: Bool = false) throws -> (NavigationSession, EndpointResolver) {
    let base = reroutingGraph()
    func junction(_ id: Int, _ x: Double, _ y: Double) -> Node {
        Node(nodeID: id, kind: .junction, floorID: nil, level: nil, x: x, y: y, refID: nil)
    }
    let corner = junction(101, 12, 20)
    let far = junction(102, 12, 40)
    let parallel = junction(103, 28, 20)
    let disconnectedFoot = junction(104, 12, 1)
    let routeFoot = try #require(base.nodes.first { $0.nodeID == 19 })
    let foot = disconnected ? disconnectedFoot : routeFoot
    func path(_ id: Int, _ from: Node, _ to: Node) -> Edge {
        Edge(edgeID: id, fromNode: from.nodeID, toNode: to.nodeID, kind: .outdoor, transitionType: nil,
             refID: nil, lengthM: hypot(to.x - from.x, to.y - from.y), access: .public, stepFree: true,
             minClearWidthM: nil, entry: .open, covered: false, widthM: 2, name: nil,
             shape: "\(from.x) \(from.y);\(to.x) \(to.y)", startBearingDeg: nil, endBearingDeg: nil, exitOnly: false)
    }
    let indoor = Building(buildingID: "C", name: "Gamma", footprint: "24 21;30 21;30 25;24 25;24 21",
                          indoorMapped: false)
    let directory = MapDirectory(buildings: base.directory.buildings + [indoor], rooms: base.directory.rooms)
    // Taking away the outdoor bypass forces the route through B and back outdoors at its exit.
    let existingEdges = throughBuilding ? base.edges.filter { $0.edgeID != 21 } : base.edges
    var nodes = base.nodes + [corner, far, parallel]
    var edges = existingEdges + [path(101, foot, corner), path(102, corner, far), path(103, corner, parallel)]
    if disconnected {
        // The south spur lets recovery use a snap 15 m from the route while the raw fix is more than 30 m away.
        let recovery = junction(105, 12, -15)
        nodes += [disconnectedFoot, recovery]
        edges.append(path(104, routeFoot, recovery))
    }
    let graph = MapGraph(nodes: nodes, edges: edges,
                         floors: base.floors, landings: base.landings, checksum: base.checksum, directory: directory)
    let search = try RouteSearch.build(graph).get()
    let resolver = EndpointResolver(graph: graph, search: search)
    let origin = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(node: 19), room: nil)
    let goal = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(node: throughBuilding ? 22 : 21), room: nil)
    var session = try NavigationSession.plan(origin: origin, destination: goal, constraints: none, positioning: gps,
                                             search: search, now: start).get()
    try session.start()
    return (session, resolver)
}

@discardableResult
private func track(_ session: inout NavigationSession, _ resolver: EndpointResolver, at second: Double,
                   x: Double = 12, y: Double = 35, accuracy: Double = 5,
                   delay: Double = 0) throws -> NavigationSession.RerouteResult? {
    let sampledAt = start.addingTimeInterval(second)
    let fix = LocationFix(point: MapPoint(x: x, y: y), accuracyM: accuracy, sampledAt: sampledAt)
    return try session.receive(fix, receivedAt: sampledAt.addingTimeInterval(delay), resolver: resolver)
}

private func searches(_ session: NavigationSession) -> Int {
    // This event occurs after suppression checks, immediately before the search, including failed searches.
    session.events.count { $0.trigger == .rerouteRequested }
}

@Test(arguments: ["on route", "inside", "boundary", "15 metres", "equals accuracy", "raw point off route", "no snap"])
func nav3DoesNotConfirmNonqualifyingTracks(scenario: String) throws {
    var (session, resolver) = try deviationTrip()
    let (x, y, accuracy): (Double, Double, Double) = switch scenario {
    case "on route": (12, 0, 5)
    case "inside": (28, 23, 5)
    case "boundary": (28, 21, 5)
    case "15 metres": (12, 15, 5)
    case "equals accuracy": (12, 25, 25)
    case "raw point off route": (5, 14, 5)
    default: (12, 70, 5)
    }
    for second in [0.0, 5, 10, 15] {
        try track(&session, resolver, at: second, x: x, y: y, accuracy: accuracy)
    }
    #expect(searches(session) == 0)
}

@Test func nav3UsesTheMeasuredSnapAndCanRerouteBeforeTrackingStarts() throws {
    var (session, resolver) = try deviationTrip()
    // The raw fix is only 13 m from the route, but snaps to the parallel path 20 m away.
    // Accuracy above 20 m is covered separately by the weak-fix track below.
    for second in [0.0, 5, 9.999] {
        try track(&session, resolver, at: second, x: 20, y: 13, accuracy: 18)
    }
    #expect(searches(session) == 0)
    #expect(session.state == .tracking)
    try track(&session, resolver, at: 10, x: 20, y: 13, accuracy: 18)
    #expect(searches(session) == 1)
    #expect(session.activeRoute.origin == Endpoint(x: 20, y: 20))
    let startPoint = try #require(session.activeRoute.geometry.first?.points.first)
    #expect(startPoint == MapPoint(x: 20, y: 20))

    var (waiting, sameResolver) = try deviationTrip()
    for second in [0.0, 5] {
        try track(&waiting, sameResolver, at: second, accuracy: 25)
    }
    #expect(waiting.state == .started)
    try track(&waiting, sameResolver, at: 10, accuracy: 25)
    #expect(searches(waiting) == 1)
    #expect(waiting.activeRoute.origin == Endpoint(x: 12, y: 35))
}

@Test(arguments: ["return", "indoor", "unusable", "gap", "stale", "future", "out of order", "invalid accuracy", "no snap"])
func nav3InterruptionRestartsAnUnfinishedCountdown(interruption: String) throws {
    var (session, resolver) = try deviationTrip()
    try track(&session, resolver, at: 0)
    try track(&session, resolver, at: 4)
    switch interruption {
    case "return": try track(&session, resolver, at: 6, y: 0)
    case "indoor": try track(&session, resolver, at: 6, x: 28, y: 23)
    case "unusable": _ = try session.receive(nil, receivedAt: start.addingTimeInterval(6), resolver: resolver)
    case "gap": break
    case "stale": try track(&session, resolver, at: 6, delay: 10.001)
    case "future": try track(&session, resolver, at: 7, delay: -1)
    case "out of order": try track(&session, resolver, at: 3, delay: 3)
    case "invalid accuracy": try track(&session, resolver, at: 6, accuracy: -.infinity)
    default: try track(&session, resolver, at: 6, y: 70)
    }
    let restart = interruption == "gap" ? 10.0 : 9.0
    // In the stale case, newer samples arrive late too, but still within the freshness limit.
    let delay = interruption == "stale" ? 10.0 : 0
    for elapsed in [0.0, 5, 9.999] {
        try track(&session, resolver, at: restart + elapsed, delay: delay)
    }
    #expect(searches(session) == 0)
    try track(&session, resolver, at: restart + 10, delay: delay)
    #expect(searches(session) == 1)
}

@Test func nav3FailedSearchIsRearmedOnlyByAnAccurateReturn() throws {
    var (session, resolver) = try deviationTrip(disconnected: true)
    let original = session.activeRoute.routeID
    for second in [0.0, 5, 10] { try track(&session, resolver, at: second) }
    #expect(searches(session) == 1)
    #expect(session.activeRoute.routeID == original)
    #expect(session.lastRerouteFailure != nil)

    _ = try session.receive(nil, receivedAt: start.addingTimeInterval(70), resolver: resolver)
    try track(&session, resolver, at: 71, x: 28, y: 23)
    try track(&session, resolver, at: 72, y: 0, accuracy: 21)
    try track(&session, resolver, at: 73, y: 16)
    for second in [74.0, 79, 84, 89] { try track(&session, resolver, at: second) }
    #expect(searches(session) == 1)
    try track(&session, resolver, at: 90, y: 0, accuracy: 20)
    for second in [91.0, 96, 101] { try track(&session, resolver, at: second) }
    #expect(searches(session) == 2)
}

@Test func nav3ReplacementNeedsASeparateFixOnTheNewRouteToRearm() throws {
    var (session, resolver) = try deviationTrip()
    for second in [0.0, 5, 10] { try track(&session, resolver, at: second) }
    #expect(searches(session) == 1)
    #expect(session.routeHistory.count == 2)
    // The new route starts at y = 35 and heads south. Its unused parallel branch is still off route.
    for second in [11.0, 16, 21, 26] {
        try track(&session, resolver, at: second, x: 28, y: 20)
    }
    #expect(searches(session) == 1)
    try track(&session, resolver, at: 27, y: 35)
    for second in [28.0, 33, 38] {
        try track(&session, resolver, at: second, x: 28, y: 20)
    }
    #expect(searches(session) == 2)
}

@Test func nav3SuppressionLeavesTheDeviationEligibleForSearch() throws {
    var (session, resolver) = try deviationTrip()
    let origin = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(node: 19), room: nil)
    let manual = try session.rerouteFromHere(origin: origin, now: start, search: resolver.search)
    guard case .switched = manual else { Issue.record("Expected the manual reroute to succeed"); return }
    try track(&session, resolver, at: -1)
    try track(&session, resolver, at: 4)
    try track(&session, resolver, at: 9)
    #expect(searches(session) == 1)
    try track(&session, resolver, at: 10)
    #expect(searches(session) == 2)
}

@Test func nav3ArrivalOnTheConfirmingFixPreemptsRerouting() throws {
    var (session, resolver) = try deviationTrip()
    try track(&session, resolver, at: 0)
    for second in 5...10 {
        try track(&session, resolver, at: Double(second), x: 28, y: 13)
    }
    #expect(session.state == .arrived)
    #expect(session.events.last?.trigger == .arrivalRule)
    #expect(searches(session) == 0)
}

@Test(arguments: ["duplicate", "out of order", "future", "stale", "invalid point", "invalid accuracy"])
func nav3OnlyValidNewSamplesAdvanceInstructions(kind: String) throws {
    var (session, graph, search) = try trip()
    let resolver = EndpointResolver(graph: graph, search: search)
    try session.start()
    let walk = session.activeRoute.simulatedWalk(startingAt: start)
    let first = try #require(walk.first)
    let later = try #require(walk.last)
    _ = try session.receive(first, receivedAt: start, resolver: resolver)
    let step = session.stepIndex

    let (sampleOffset, receiptOffset): (Double, Double) = switch kind {
    case "duplicate": (0, 1)
    case "out of order": (-1, 1)
    case "future": (2, 1)
    case "stale": (1, 12)
    default: (1, 1)
    }
    let point = kind == "invalid point" ? MapPoint(x: .nan, y: later.point.y) : later.point
    let bad = LocationFix(point: point, accuracyM: kind == "invalid accuracy" ? -1 : 5,
                          sampledAt: start.addingTimeInterval(sampleOffset))
    _ = try session.receive(bad, receivedAt: start.addingTimeInterval(receiptOffset), resolver: resolver)
    #expect(session.stepIndex == step)

    let nextTime = start.addingTimeInterval(receiptOffset + 1)
    let good = LocationFix(point: later.point, accuracyM: 5, sampledAt: nextTime)
    _ = try session.receive(good, receivedAt: nextTime, resolver: resolver)
    #expect(session.stepIndex > step)
}

@Test func nav3DuplicateStillResetsTheArrivalCountdown() throws {
    var (session, resolver) = try deviationTrip()
    for second in 0...4 {
        try track(&session, resolver, at: Double(second), x: 28, y: 0)
    }
    try track(&session, resolver, at: 4, x: 28, y: 0, delay: 0.5)
    for second in 5...9 {
        try track(&session, resolver, at: Double(second), x: 28, y: 0)
    }
    #expect(session.state != .arrived)
    try track(&session, resolver, at: 10, x: 28, y: 0)
    #expect(session.state == .arrived)
    #expect(searches(session) == 0)
}

@Test func nav3RecoveryClearsTheFailureWhileStillWaitingForTracking() throws {
    var (session, resolver) = try deviationTrip(disconnected: true)
    for second in [0.0, 5, 10] { try track(&session, resolver, at: second) }
    #expect(searches(session) == 1)
    #expect(session.state == .started)
    #expect(session.lastRerouteFailure != nil)

    try track(&session, resolver, at: 11, y: -34)
    #expect(session.state == .started)
    #expect(session.holdUntil == nil)
    #expect(session.lastRerouteFailure == nil)
    #expect(session.events.last?.trigger == .backOnRoute)
    for second in [12.0, 17, 22] { try track(&session, resolver, at: second) }
    #expect(searches(session) == 2)
}

@Test func nav3PauseAndResumePreserveAnAttemptOnTheSameLeg() throws {
    var (session, resolver) = try deviationTrip(disconnected: true)
    for second in [0.0, 5, 10] { try track(&session, resolver, at: second) }
    #expect(searches(session) == 1)
    try session.pause()
    try session.resume()

    // Even after the failed-search hold expires, this is the same deviation.
    for second in [71.0, 76, 81] { try track(&session, resolver, at: second) }
    #expect(searches(session) == 1)
}

@Test func nav3ASecondOutdoorLegCanReportItsOwnDeviation() throws {
    var (session, resolver) = try deviationTrip(disconnected: true, throughBuilding: true)
    let firstLeg = session.currentRouteLeg
    #expect(firstLeg.mode == .outdoor)
    for second in [0.0, 5, 10] { try track(&session, resolver, at: second) }
    #expect(searches(session) == 1)
    #expect(session.lastRerouteFailure != nil)

    try session.advanceLeg(to: .indoor)
    #expect(session.currentRouteLeg.mode == .indoor)
    try session.advanceLeg(to: .outdoor)
    #expect(session.currentRouteLeg.mode == .outdoor)
    #expect(session.currentRouteLeg.instructions.lowerBound > firstLeg.instructions.lowerBound)

    for second in [21.0, 26, 31] { try track(&session, resolver, at: second) }
    #expect(searches(session) == 2)
}
