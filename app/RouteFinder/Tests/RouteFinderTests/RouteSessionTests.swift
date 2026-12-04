import Foundation
import MapStore
@testable import RouteFinder
import Testing

private let now = Date(timeIntervalSinceReferenceDate: 0)
private let manual = NavigationSession.Positioning(outdoor: false, indoor: false)
private let outdoorGPS = NavigationSession.Positioning(outdoor: true, indoor: false)
private let eastOfGGBL = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: 276498, y: 4685981, maxSnapDistanceM: 20), room: nil)

private func session(to room: String, positioning: NavigationSession.Positioning = manual) throws -> (NavigationSession, MapGraph, RouteSearch) {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let target = try #require(graph.directory.rooms.first { $0.roomID == room })
    let destination = ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: target.nodeID), room: target)
    let planned = try NavigationSession.plan(origin: eastOfGGBL, destination: destination, constraints: none,
                                             positioning: positioning, search: search, now: now).get()
    return (planned, graph, search)
}

@Test func legsSplitByModeAndFloorAndCoverTheRouteExactly() throws {
    let (trip, _, _) = try session(to: "DOW-2114")
    let route = trip.activeRoute
    #expect(route.legs.map(\.mode) == [.outdoor, .indoor, .indoor, .indoor])
    #expect(route.legs.map(\.floorID) == [nil, "GGBL-2", "GGBL-1", "DOW-2"])
    #expect(route.legs.flatMap { Array($0.edgeOccurrences) } == Array(route.path.halfEdges.indices))
    #expect(route.legs.flatMap { Array($0.instructions) } == Array(route.instructions.indices))
    #expect(route.legs.reduce(0) { $0 + $1.timeMS } == route.path.metrics.timeMS)
    #expect(route.legs.reduce(0) { $0 + $1.distanceMM } == route.path.metrics.distanceMM)
    #expect(route.instructions[route.legs[1].instructions.lowerBound].kind == .enterBuilding)
    #expect(route.instructions[route.legs[2].instructions.lowerBound].kind == .stairsDown)
    #expect(route.instructions[route.legs[3].instructions.lowerBound].kind == .takeConnector)
    for leg in route.legs {
        #expect(route.instructions[leg.instructions].allSatisfy { $0.floorID == leg.floorID })
    }
}

@Test func metricsCountWhatThePathWalks() throws {
    let (trip, _, _) = try session(to: "DOW-2114")
    let metrics = trip.activeRoute.path.metrics
    #expect((metrics.stairs, metrics.elevators, metrics.connectors) == (1, 0, 1))

    let (graph, search) = try loadFinder("A2B_FIXTURE")
    let (from, stairsTo, liftTo) = (try graph.node("DOW-101"), try graph.node("DOW-201"), try graph.node("DOW-501"))
    let stairs = try #require(search.baselineRoute(from: Endpoint(node: from), to: Endpoint(node: stairsTo), constraints: none).path)
    #expect((stairs.metrics.stairs, stairs.metrics.elevators, stairs.metrics.floorChanges) == (1, 0, 1))
    let lift = try #require(search.baselineRoute(from: Endpoint(node: from), to: Endpoint(node: liftTo), constraints: none).path)
    #expect(lift.metrics.stairs == 0 && lift.metrics.elevators == 1)
    #expect(try lift.halfEdges.count { try graph.edge($0.edgeID).kind == .elevator } == lift.metrics.floorChanges)
    #expect(lift.instructions(in: graph).count { $0.kind == .elevator } == 1)
}

@Test func tapsWalkTheWholeRouteAcrossLegsAndStopAtTheLastStep() throws {
    var (trip, _, _) = try session(to: "DOW-2114")
    let route = trip.activeRoute
    try trip.start()
    #expect(trip.currentInstruction.kind == .start && trip.leg == .outdoor(positioningEnabled: false))
    #expect(trip.remainingTimeMS == route.path.metrics.timeMS && trip.remainingInstructions == route.instructions)
    #expect(!trip.offersManualArrival && trip.lastConfirmedLandmark == nil)

    var previousTime = trip.remainingTimeMS
    for step in 1..<route.instructions.count {
        try trip.advanceStep()
        #expect(trip.stepIndex == step)
        #expect(trip.currentInstruction == route.instructions[step])
        #expect(trip.state == .started)
        #expect(trip.leg == (route.leg(atStep: step).mode == .outdoor ? .outdoor(positioningEnabled: false) : .indoor(positioningEnabled: false)))
        #expect(trip.remainingTimeMS <= previousTime)
        previousTime = trip.remainingTimeMS
        #expect(trip.isOnFinalIndoorLeg == route.legs[route.legs.count - 1].instructions.contains(step))
        #expect(trip.offersManualArrival == trip.isOnFinalIndoorLeg)
    }
    #expect(trip.isOnFinalStep && trip.remainingTimeMS == 0)
    #expect(trip.lastConfirmedLandmark?.number == route.instructions[route.instructions.count - 2].landmark?.number)
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try trip.advanceStep() }
    #expect(trip.stepIndex == route.instructions.count - 1)
}

@Test func imInsideJumpsToTheDoorAndStaysPutWithNoLegAhead() throws {
    var (trip, _, _) = try session(to: "DOW-2114", positioning: outdoorGPS)
    let route = trip.activeRoute
    try trip.start()
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try trip.advanceStep() }
    try trip.advanceLeg(to: .indoor)
    #expect(trip.currentInstruction.kind == .enterBuilding && trip.leg == .indoor(positioningEnabled: false))
    let door = trip.stepIndex
    try trip.advanceStep()
    // No outdoor leg is left to jump to, and an indoor one isn't a change of mode.
    try trip.advanceLeg(to: .indoor)
    #expect(trip.stepIndex == door + 1)
    try trip.advanceLeg(to: .outdoor)
    #expect(trip.stepIndex == door + 1 && trip.leg == .outdoor(positioningEnabled: true))
    #expect(door == route.legs[1].instructions.lowerBound)
}

@Test func landmarksDriveFixMyLocationWithoutInternalIDs() throws {
    let (trip, graph, _) = try session(to: "DOW-2114")
    #expect(!trip.routeLandmarks.isEmpty)
    #expect(Set(trip.routeLandmarks.map(\.roomID)).count == trip.routeLandmarks.count)
    #expect(trip.routeLandmarks.allSatisfy { !$0.isPrivate && $0.suiteParent == nil })
    #expect(trip.routeLandmarks.allSatisfy { room in graph.directory.rooms.contains(room) })
}

@Test func undoingAnArrivalReturnsToTheFinalStepAndRecordsNothing() throws {
    var (trip, _, _) = try session(to: "DOW-2114")
    try trip.start()
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try trip.undoArrival() }
    try trip.arrive(by: .userArrived)
    #expect(trip.arrivalResult != nil)
    try trip.undoArrival()
    #expect(trip.state == .started && trip.arrivalResult == nil)
    #expect(trip.isOnFinalStep && trip.leg == .indoor(positioningEnabled: false))
    #expect(trip.events.last?.trigger == .arrivalUndone)
    try trip.arrive(by: .userArrived)
    try trip.finishArrival()
    #expect(trip.state == .ended)
}

@Test func anUndoneOutdoorArrivalRearmsOnlyAfterLeavingTheRadius() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let goal = try #require(graph.edges.first { $0.kind == .outdoor && $0.lengthM > 80 })
    let node = try #require(graph.nodes.first { $0.nodeID == goal.toNode })
    let destination = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(node: node.nodeID), room: nil)
    var trip = try NavigationSession.plan(origin: eastOfGGBL, destination: destination, constraints: none,
                                          positioning: outdoorGPS, search: search, now: now).get()
    try trip.start()
    let here = trip.destinationPoint, away = MapPoint(x: here.x + 40, y: here.y)
    func fix(_ point: MapPoint, _ at: Double) throws {
        try trip.arrivalGPS(point: point, accuracyM: 5, sampledAt: at, receivedAt: at)
    }
    for at in 0...5 { try fix(here, Double(at)) }
    #expect(trip.state == .arrived)
    try trip.undoArrival()
    #expect(trip.state == .started && trip.isOnFinalStep)
    for at in 6...20 { try fix(here, Double(at)) }
    #expect(trip.state == .started)
    try fix(away, 21)
    for at in 22...27 { try fix(here, Double(at)) }
    #expect(trip.state == .arrived)
}

@Test func rerouteFromTheCurrentStepReportsTheChangeInTime() throws {
    var (trip, _, search) = try session(to: "DOW-2114")
    try trip.start()
    while !trip.isOnFinalIndoorLeg { try trip.advanceStep() }
    let origin = trip.currentStepOrigin
    #expect(origin.type == .indoorRoom)
    let left = trip.remainingTimeMS
    let result = try trip.rerouteFromHere(origin: origin, now: now, search: search)
    guard case .switched(let route) = result else { Issue.record("expected a switch, got \(result)"); return }
    #expect(trip.lastRerouteChangeMS == route.path.metrics.timeMS - left)
    #expect(trip.stepIndex == 1 && trip.activeRoute == route)
    #expect(result.message == "Route updated.")
}

@Test func aRerouteKeepsTheLastConfirmedPlaceAndAddsNoTap() throws {
    var (trip, _, search) = try session(to: "DOW-2114")
    try trip.start()
    while trip.currentInstruction.text != "Turn left toward room 2114" { try trip.advanceStep() }
    let confirmed = try #require(trip.lastConfirmedLandmark)
    let blocked = trip.activeRoute.edgeIDs(of: trip.currentInstruction)
    guard case .switched = try trip.reportUnavailable(.edges(blocked), origin: trip.currentStepOrigin, now: now, search: search) else {
        Issue.record("expected a switch"); return
    }
    #expect(trip.lastConfirmedLandmark == confirmed)
    #expect(trip.currentInstruction.kind != .start)
    #expect(trip.remainingTimeMS == trip.activeRoute.path.metrics.timeMS)
    // A second reroute before any tap starts from the same place.
    guard case .switched = try trip.rerouteFromHere(origin: trip.currentStepOrigin, now: now.addingTimeInterval(20), search: search) else {
        Issue.record("expected a switch"); return
    }
    #expect(trip.lastConfirmedLandmark == confirmed)
}

@Test func theOriginOfTheFirstStepIsTheRoutesOwn() throws {
    let (trip, _, _) = try session(to: "DOW-2114")
    #expect(trip.currentStepOrigin.endpoint == eastOfGGBL.endpoint)
    #expect(trip.currentStepOrigin.type == .outdoorPoint)
}

@Test func everyRerouteResultHasPlainText() {
    let failures: [NavigationSession.RerouteFailure] = [.noRouteUnderConstraints([.stepFree]), .noRoute, .privateAccessOnly,
                                                        .unresolvedEndpoint, .blockedByExclusions, .noKnownOrigin]
    let results: [NavigationSession.RerouteResult] = [.atDestination, .suppressed, .recorded] + failures.map { .keptRoute($0) }
    #expect(Set(results.map(\.message)).count == results.count)
}

@Test func theWheelchairOptionExplainsATripItCantRoute() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    // The only public room with no step-free route from here.
    let target = try #require(graph.directory.rooms.first { $0.roomID == "GGBL-1416" })
    let destination = ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: target.nodeID), room: target)
    let result = NavigationSession.plan(origin: eastOfGGBL, destination: destination, constraints: Constraints(stepFree: true),
                                        positioning: manual, search: search, now: now)
    guard case .failure(let failure) = result else { Issue.record("expected no step-free route"); return }
    #expect(failure.message == "No route from here fits your accessibility settings.")
}

@Test func aBlockedStepNamesItsEdges() throws {
    let (trip, _, _) = try session(to: "DOW-2114")
    let route = trip.activeRoute
    for step in route.instructions {
        #expect(route.edgeIDs(of: step) == step.edgeOccurrences.map { route.path.halfEdges[$0].edgeID })
    }
}
