import Foundation
@testable import RouteFinder
import Testing

private let t0 = Date(timeIntervalSinceReferenceDate: 0)

private func fixtureSession(origin: Endpoint, type: EndpointType = .indoorRoom, outdoor: Bool = false,
                            indoor: Bool = false) throws -> (NavigationSession, RouteSearch) {
    let search = try RouteSearch.build(reroutingGraph()).get()
    let session = try NavigationSession.plan(
        origin: ResolvedEndpoint(type: type, endpoint: origin, room: nil),
        destination: ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 15), room: nil),
        constraints: Constraints(), positioning: NavigationSession.Positioning(outdoor: outdoor, indoor: indoor),
        search: search, now: t0).get()
    return (session, search)
}

@Test func outdoorLifecycleRequiresAccurateNearbyFixAndLogsTriggers() throws {
    var (session, search) = try fixtureSession(origin: Endpoint(node: 5), outdoor: true)
    let baseline = session.activeRoute
    let alternatives = search.alternativeRoutes(from: Endpoint(node: 5), to: Endpoint(node: 15), constraints: Constraints(),
                                                baseline: baseline.path, request: try #require(AlternativeRequest(allIndoor: true)))
    session.attachOptions(offeredPaths: [baseline.path] + alternatives.paths, baselineLabels: alternatives.baselineLabels,
                          now: t0, search: search)
    let sessionID = session.id
    try session.selectOption(alternatives.paths[0].pathID)
    try session.selectOption(baseline.path.pathID)
    try session.start()
    #expect(session.id == sessionID)
    #expect(session.state == .started)
    #expect(session.positioningRuns)
    #expect(throws: NavigationSession.SessionError.inaccurateFix) {
        try session.gpsFix(accuracyM: 21, distanceToLegM: 2)
    }
    try session.gpsFix(accuracyM: 20, distanceToLegM: 30)
    try session.reportOffRoute(now: t0)
    let far = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: 20, y: -100, maxSnapDistanceM: 20), room: nil)
    #expect(try session.rerouteOffRoute(origin: far, now: t0, search: search) == .keptRoute(.unresolvedEndpoint))
    #expect(session.state == .tracking)
    #expect(session.isHeld(at: t0))
    try session.arrive(by: .userArrived)
    #expect(!session.positioningRuns)
    try session.finishArrival()
    #expect(session.state == .ended)
    #expect(session.events.map(\.trigger) == [.plan, .selectOption, .selectOption, .go, .gpsAccurate, .offRouteConfirmed,
                                               .rerouteRequested, .rerouteFailed, .userArrived,
                                               .arrivalScreenDismissed])
}

@Test func manualIndoorLegDoesNotStartPositioningOrEnterTracking() throws {
    var (session, _) = try fixtureSession(origin: Endpoint(node: 3))
    #expect(session.leg == .indoor(positioningEnabled: false))
    try session.start()
    #expect(!session.positioningRuns)
    try session.advanceStep()
    #expect(session.state == .started)
    #expect(session.stepIndex == 1)
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try session.reportOffRoute(now: t0) }
    try session.arrive(by: .userArrived)
    #expect(session.state == .arrived)
    #expect(!session.positioningRuns)
}

@Test func enabledIndoorPositioningUsesConfidenceGateAndPauseRestoresState() throws {
    var (session, _) = try fixtureSession(origin: Endpoint(node: 3), indoor: true)
    try session.start()
    #expect(session.positioningRuns)
    #expect(throws: NavigationSession.SessionError.inaccurateFix) { try session.indoorPosition(confidence: 0.79) }
    try session.indoorPosition(confidence: 0.8)
    try session.pause()
    #expect(!session.positioningRuns)
    try session.resume()
    #expect(session.state == .tracking)
    #expect(session.positioningRuns)
}

@Test func invalidTransitionsAndUnapprovedArrivalCannotMutateSession() throws {
    var (session, _) = try fixtureSession(origin: Endpoint(node: 3))
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try session.arrive(by: .go) }
    #expect(session.state == .planned)
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try session.advanceStep() }
    #expect(session.state == .planned)
}

@Test func outdoorManualModeUsesStepsUntilLegEnds() throws {
    var (session, _) = try fixtureSession(origin: Endpoint(x: 16, y: 1, maxSnapDistanceM: 20), type: .outdoorPoint)
    #expect(session.leg == .outdoor(positioningEnabled: false))
    try session.start()
    #expect(!session.positioningRuns)
    try session.advanceStep()
    #expect(session.state == .started)
    #expect(session.stepIndex == 1)
}

@Test func planPassesTheBaselineFailureThrough() throws {
    let search = try RouteSearch.build(reroutingGraph()).get()
    let room = ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 15), room: nil)
    let result = NavigationSession.plan(origin: room, destination: room, constraints: Constraints(),
                                        positioning: NavigationSession.Positioning(outdoor: false, indoor: false),
                                        search: search, now: t0)
    #expect(throws: NavigationSession.PlanFailure(outcome: .samePlace)) { try result.get() }
}

@Test func cancellingWorksFromEveryActiveState() throws {
    for prepare in [{ _ in }, { try $0.start() }, { try $0.start(); try $0.gpsFix(accuracyM: 5, distanceToLegM: 1) },
                    { try $0.start(); try $0.gpsFix(accuracyM: 5, distanceToLegM: 1); try $0.reportOffRoute(now: t0) },
                    { try $0.start(); try $0.pause() }] as [(inout NavigationSession) throws -> Void] {
        var (session, _) = try fixtureSession(origin: Endpoint(x: 16, y: 1, maxSnapDistanceM: 20), type: .outdoorPoint,
                                              outdoor: true)
        try prepare(&session)
        try session.cancel()
        #expect(session.state == .ended)
        #expect(session.events.last?.trigger == .cancelled)
    }
}

// MARK: - NAV-6 arrival rules

private let outdoorGPS = NavigationSession.Positioning(outdoor: true, indoor: false)

private func destination(_ type: EndpointType) -> ResolvedEndpoint {
    type == .outdoorPoint ? ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: 24, y: 1, maxSnapDistanceM: 20), room: nil)
        : ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 15), room: nil)
}

/// Starts outdoors at (16, 1) unless told to start in room A-101.
private func arrivalSession(_ type: EndpointType = .outdoorPoint, indoorStart: Bool = false,
                            positioning: NavigationSession.Positioning = outdoorGPS,
                            mode: NavigationSession.IndoorPositioningMode = .manual) throws -> NavigationSession {
    let origin = indoorStart ? ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 3), room: nil)
        : ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: 16, y: 1, maxSnapDistanceM: 20), room: nil)
    return try NavigationSession.plan(origin: origin, destination: destination(type), constraints: Constraints(),
                                      positioning: positioning, search: RouteSearch.build(reroutingGraph()).get(), now: t0,
                                      indoorPositioningMode: mode).get()
}

/// `x` is metres east of the session's arrival point, so the 15 m radius reads the same on any destination.
private func gps(_ session: inout NavigationSession, _ time: Double, x: Double = 15,
                 accuracy: Double = 20, delay: Double = 0, missing: Bool = false) throws {
    let point = MapPoint(x: session.destinationPoint.x + x, y: session.destinationPoint.y)
    try session.arrivalGPS(point: missing ? nil : point, accuracyM: accuracy, sampledAt: time, receivedAt: time + delay)
}

@Test func outdoorArrivalIncludesRadiusAndDurationBoundaries() throws {
    var session = try arrivalSession()
    try session.start()
    for time in [0.0, 2, 4, 4.999] { try gps(&session, time) }
    #expect(session.state == .started)
    try gps(&session, 5)
    #expect(session.state == .arrived)
    #expect(!session.positioningRuns)
    #expect(session.arrivalResult?.destination == session.destination)
    try session.finishArrival()
    #expect(session.state == .ended)
    #expect(session.arrivalResult?.sessionID == session.id)
}

@Test(arguments: ["outside", "gap", "stale", "inaccurate", "negative", "missing", "nonfinite", "backwards", "future", "pause"])
func interruptedGPSRequiresANewFiveSeconds(interruption: String) throws {
    var session = try arrivalSession()
    try session.start()
    try gps(&session, 0)
    try gps(&session, 2)
    switch interruption {
    case "outside": try gps(&session, 3, x: 15.001)
    case "gap": break
    case "stale": try gps(&session, 3, delay: 2.001)
    case "inaccurate": try gps(&session, 3, accuracy: 20.001)
    case "negative": try gps(&session, 3, accuracy: -1)
    case "missing": try gps(&session, 3, missing: true)
    case "nonfinite": try gps(&session, 3, x: .nan)
    case "backwards": try gps(&session, 1)
    case "future": try gps(&session, 3, delay: -1)
    default:
        try session.pause()
        try gps(&session, 3)
        try session.resume()
    }
    for time in [5.0, 7, 9, 9.999] { try gps(&session, time) }
    #expect(session.state == .started)
    try gps(&session, 10)
    #expect(session.state == .arrived)
}

@Test(arguments: [NavigationSession.State.started, .tracking, .paused, .deviated],
      [EndpointType.indoorRoom, .outdoorPoint])
func manualArrivalWorksThroughoutStartedTrips(state: NavigationSession.State, type: EndpointType) throws {
    var session = try arrivalSession(type)
    try session.start()
    if state == .tracking || state == .deviated {
        try session.gpsFix(accuracyM: 1, distanceToLegM: 0)
    }
    if state == .deviated { try session.reportOffRoute(now: t0) }
    if state == .paused { try session.pause() }
    try session.arrive(by: .userArrived)
    #expect(session.state == .arrived)
    #expect(session.arrivalResult?.destination.type == type)
}

@Test(arguments: [NavigationSession.IndoorPositioningMode.manual, .suggest, .automatic],
      [EndpointType.indoorRoom, .outdoorPoint])
func indoorSignalRequiresIndoorDestinationAndAutomaticMode(mode: NavigationSession.IndoorPositioningMode,
                                                          type: EndpointType) throws {
    var session = try arrivalSession(type, indoorStart: true, positioning: .init(outdoor: false, indoor: true), mode: mode)
    try session.start()
    if type == .indoorRoom {
        for time in 0...6 { try gps(&session, Double(time)) }
        #expect(session.state == .started)
    }
    try session.indoorArrivalSignal()
    #expect(session.state == (type == .indoorRoom && mode == .automatic ? .arrived : .started))
}

@Test func unverifiedArrivalCannotBypassRulesAndCancellationHasNoHint() throws {
    var session = try arrivalSession()
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try session.arrive(by: .userArrived) }
    try gps(&session, 0)
    #expect(session.state == .planned)
    try session.start()
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try session.arrive(by: .arrivalRule) }
    #expect(throws: NavigationSession.SessionError.invalidTransition(.started, .ended)) { try session.finishArrival() }
    try session.pause()
    try session.cancel()
    try session.arrive(by: .userArrived)
    #expect(session.state == .ended)
    #expect(session.arrivalResult == nil)
    #expect(!session.events.contains { $0.to == .arrived })
}

/// Cancelling can end any active trip, but dismissing the arrival screen can only end one that arrived.
@Test func onlyAnArrivedTripCanFinish() throws {
    var session = try arrivalSession()
    #expect(throws: NavigationSession.SessionError.invalidTransition(.planned, .ended)) { try session.finishArrival() }
    try session.start()
    #expect(throws: NavigationSession.SessionError.invalidTransition(.started, .ended)) { try session.finishArrival() }
    try session.gpsFix(accuracyM: 1, distanceToLegM: 0)
    #expect(throws: NavigationSession.SessionError.invalidTransition(.tracking, .ended)) { try session.finishArrival() }
    try session.reportOffRoute(now: t0)
    #expect(throws: NavigationSession.SessionError.invalidTransition(.deviated, .ended)) { try session.finishArrival() }
    try session.pause()
    #expect(throws: NavigationSession.SessionError.invalidTransition(.paused, .ended)) { try session.finishArrival() }
    #expect(session.state == .paused)
}

/// The reverse of `onlyAnArrivedTripCanFinish`: a completed trip is never logged as cancelled.
@Test func anArrivedTripCannotBeCancelled() throws {
    var session = try arrivalSession()
    try session.start()
    try session.arrive(by: .userArrived)
    #expect(throws: NavigationSession.SessionError.invalidTransition(.arrived, .ended)) { try session.cancel() }
    #expect(session.state == .arrived)
    #expect(session.events.last?.trigger == .userArrived)
    try session.finishArrival()
    #expect(session.events.last?.trigger == .arrivalScreenDismissed)
}

@Test(arguments: [EndpointType.indoorRoom, .outdoorPoint])
func repeatedAndCompetingSignalsRecordOneArrival(type: EndpointType) throws {
    var session = try arrivalSession(type, mode: .automatic)
    try session.start()
    if type == .outdoorPoint {
        for time in 0...5 { try gps(&session, Double(time)) }
    } else {
        try session.indoorArrivalSignal()
    }
    try session.arrive(by: .userArrived)
    try session.indoorArrivalSignal()
    try gps(&session, 6)
    #expect(session.events.filter { $0.to == .arrived }.count == 1)
    try session.finishArrival()
    try session.arrive(by: .userArrived)
    try session.indoorArrivalSignal()
    try gps(&session, 7)
    #expect(session.events.filter { $0.to == .arrived }.count == 1)
    #expect(session.state == .ended)
}

@Test func selectedEntranceAndRuleStayFixedThroughRerouting() throws {
    let search = try RouteSearch.build(reroutingGraph()).get()
    let entrance = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(node: 5, building: "A", entranceEdgeID: 4), room: nil)
    let origin = ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 13), room: nil)
    var session = try NavigationSession.plan(origin: origin, destination: entrance, constraints: Constraints(),
                                             positioning: outdoorGPS, search: search, now: t0).get()
    #expect(session.destinationPoint == MapPoint(x: 10, y: 0))
    let baseline = session.activeRoute.path
    let alternatives = search.alternativeRoutes(from: origin.endpoint, to: entrance.endpoint, constraints: Constraints(),
                                                baseline: baseline, request: try #require(AlternativeRequest(allIndoor: true)))
    session.attachOptions(offeredPaths: [baseline] + alternatives.paths, baselineLabels: alternatives.baselineLabels,
                          now: t0, search: search)
    try session.selectOption(alternatives.paths[0].pathID)
    try session.selectOption(baseline.pathID)
    try session.start()
    let outside = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: 17, y: 1, maxSnapDistanceM: 20), room: nil)
    guard case .switched = try session.rerouteFromHere(origin: outside, now: t0, search: search) else {
        Issue.record("expected a new route"); return
    }
    #expect(session.activeRoute.path.nodeIDs.last == 5)
    #expect(session.destination == entrance)
    for time in 0...5 { try gps(&session, Double(time)) }
    #expect(session.state == .arrived)
    #expect(session.arrivalResult?.destination.endpoint.entranceEdgeID == 4)
}

@Test func manualArrivalWinsOverLaterAutomaticSignals() throws {
    var session = try arrivalSession()
    try session.start()
    for time in 0...4 { try gps(&session, Double(time)) }
    try session.arrive(by: .userArrived)
    try gps(&session, 5)
    try session.arrive(by: .userArrived)
    #expect(session.events.filter { $0.to == .arrived }.map(\.trigger) == [.userArrived])
}

@Test func indoorRuleSurvivesOutdoorRerouteAndModeChanges() throws {
    let search = try RouteSearch.build(reroutingGraph()).get()
    var session = try arrivalSession(.indoorRoom, indoorStart: true, positioning: .init(outdoor: true, indoor: true), mode: .automatic)
    try session.start()
    try session.pause()
    try session.indoorArrivalSignal()
    #expect(session.state == .paused)
    try session.resume()
    let outside = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: 16, y: 1, maxSnapDistanceM: 20), room: nil)
    _ = try session.rerouteFromHere(origin: outside, now: t0, search: search)
    #expect(session.leg == .outdoor(positioningEnabled: true))
    for time in 0...6 { try gps(&session, Double(time)) }
    #expect(session.state == .started)
    #expect(session.destination.type == .indoorRoom)
    session.indoorPositioningMode = .suggest
    try session.indoorArrivalSignal()
    #expect(session.state == .started)
    session.indoorPositioningMode = .automatic
    try session.indoorArrivalSignal()
    #expect(session.state == .arrived)
}

@Test func planningRequiresAFiniteFixedDestination() throws {
    let bad = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: .nan, y: 0), room: nil)
    let origin = ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 3), room: nil)
    let result = NavigationSession.plan(origin: origin, destination: bad, constraints: Constraints(), positioning: outdoorGPS,
                                        search: try RouteSearch.build(reroutingGraph()).get(), now: t0)
    #expect(throws: NavigationSession.PlanFailure(outcome: .unresolvedEndpoint)) { try result.get() }
}

@Test func offPathRequestArrivesAtTheFixedRouteEndpointAfterRerouting() throws {
    let search = try RouteSearch.build(reroutingGraph()).get()
    let requested = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: 16, y: 19, maxSnapDistanceM: 20), room: nil)
    var session = try NavigationSession.plan(origin: ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 13), room: nil),
                                             destination: requested, constraints: Constraints(), positioning: outdoorGPS,
                                             search: search, now: t0).get()
    #expect(session.destinationPoint == MapPoint(x: 16, y: 0))
    #expect(session.destination.endpoint.place == .point(x: 16, y: 19))
    try session.start()
    let point = session.destinationPoint
    for time in [0.0, 2] { try session.arrivalGPS(point: point, accuracyM: 20, sampledAt: time, receivedAt: time) }
    let result = try session.rerouteFromHere(origin: ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 1), room: nil),
                                             now: t0, search: search)
    guard case .switched(let replacement) = result else { Issue.record("expected a new route, got \(result)"); return }
    #expect(replacement.path.destinationPoint == point)
    #expect(session.destinationPoint == point)
    #expect(session.destination == requested)
    // The reroute doesn't restart the five seconds, which began before it.
    for time in [4.0, 4.999] { try session.arrivalGPS(point: point, accuracyM: 20, sampledAt: time, receivedAt: time) }
    #expect(session.state == .started)
    try session.arrivalGPS(point: point, accuracyM: 20, sampledAt: 5, receivedAt: 5)
    #expect(session.state == .arrived)
    #expect(session.events.filter { $0.to == .arrived }.count == 1)
    #expect(session.arrivalResult?.destination == requested)
}

@Test(arguments: [EndpointType.indoorRoom, .outdoorPoint])
func generatedArrivalInstructionDoesNotCompleteTrip(type: EndpointType) throws {
    let graph = reroutingGraph()
    let search = try RouteSearch.build(graph).get()
    var session = try NavigationSession.plan(origin: ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 13), room: nil),
                                             destination: ResolvedEndpoint(type: type, endpoint: Endpoint(node: 1), room: nil),
                                             constraints: Constraints(), positioning: outdoorGPS, search: search, now: t0).get()
    let path = session.activeRoute.path
    for started in [false, true] {
        if started { try session.start() }
        let events = session.events
        let instructions = InstructionSynthesizer.instructions(for: path, in: graph)
        #expect(instructions.last?.kind == .arrive)
        #expect(instructions.flatMap(\.edgeOccurrences).sorted() == Array(path.halfEdges.indices))
        #expect(session.state == (started ? .started : .planned))
        #expect(session.events == events)
        #expect(session.arrivalResult == nil)
    }
}
