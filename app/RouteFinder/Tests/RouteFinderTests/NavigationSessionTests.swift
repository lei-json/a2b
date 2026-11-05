@testable import RouteFinder
import Testing

private func destination(_ type: EndpointType = .outdoorPoint) -> ResolvedEndpoint {
    ResolvedEndpoint(type: type, endpoint: Endpoint(x: 0, y: 0), room: nil)
}

@Test func outdoorLifecycleRequiresAccurateNearbyFixAndLogsTriggers() throws {
    var session = try NavigationSession(baselineRouteID: "R0", options: ["R1"],
                                    firstLeg: .outdoor(positioningEnabled: true), destination: destination(), routingDestination: MapPoint(x: 0, y: 0))
    let sessionID = session.id
    try session.selectOption("R1")
    try session.start()
    #expect(session.id == sessionID)
    #expect(session.state == .started)
    #expect(session.positioningRuns)
    #expect(throws: NavigationSession.SessionError.inaccurateFix) {
        try session.gpsFix(accuracyM: 21, distanceToLegM: 2)
    }
    try session.gpsFix(accuracyM: 20, distanceToLegM: 30)
    try session.reportOffRoute()
    try session.requestReroute()
    try session.rerouteFailed()
    #expect(session.state == .tracking)
    #expect(session.rerouteHold)
    try session.arrive(by: .userArrived)
    #expect(!session.positioningRuns)
    try session.finishArrival()
    #expect(session.state == .ended)
    #expect(session.events.map(\.trigger) == [.plan, .selectOption, .go, .gpsAccurate, .offRouteConfirmed,
                                               .rerouteRequested, .rerouteFailed, .userArrived,
                                               .arrivalScreenDismissed])
}

@Test func manualIndoorLegDoesNotStartPositioningOrEnterTracking() throws {
    var session = try NavigationSession(baselineRouteID: "R0", firstLeg: .indoor(positioningEnabled: false), destination: destination(.indoorRoom), routingDestination: MapPoint(x: 0, y: 0))
    try session.start()
    #expect(!session.positioningRuns)
    try session.advanceStep()
    #expect(session.state == .started)
    #expect(session.stepIndex == 1)
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try session.reportOffRoute() }
    try session.arrive(by: .userArrived)
    #expect(session.state == .arrived)
    #expect(!session.positioningRuns)
}

@Test func enabledIndoorPositioningUsesConfidenceGateAndPauseRestoresState() throws {
    var session = try NavigationSession(baselineRouteID: "R0", firstLeg: .indoor(positioningEnabled: true), destination: destination(.indoorRoom), routingDestination: MapPoint(x: 0, y: 0))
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
    var session = try NavigationSession(baselineRouteID: "R0", firstLeg: .indoor(positioningEnabled: false), destination: destination(.indoorRoom), routingDestination: MapPoint(x: 0, y: 0))
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try session.arrive(by: .go) }
    #expect(session.state == .planned)
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try session.advanceStep() }
    #expect(session.state == .planned)
}

@Test func outdoorManualModeUsesStepsUntilLegEnds() throws {
    var session = try NavigationSession(baselineRouteID: "R0", firstLeg: .outdoor(positioningEnabled: false), destination: destination(), routingDestination: MapPoint(x: 0, y: 0))
    try session.start()
    #expect(!session.positioningRuns)
    try session.advanceStep()
    #expect(session.state == .started)
    #expect(session.stepIndex == 1)
}

private func gps(_ session: inout NavigationSession, _ time: Double, x: Double = 15,
                 accuracy: Double = 20, delay: Double = 0, missing: Bool = false) throws {
    try session.arrivalGPS(point: missing ? nil : MapPoint(x: x, y: 0), accuracyM: accuracy,
                           sampledAt: time, receivedAt: time + delay)
}

@Test func outdoorArrivalIncludesRadiusAndDurationBoundaries() throws {
    var session = try NavigationSession(baselineRouteID: "R0", firstLeg: .outdoor(positioningEnabled: true),
                                        destination: destination(), routingDestination: MapPoint(x: 0, y: 0))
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
    var session = try NavigationSession(baselineRouteID: "R0", firstLeg: .outdoor(positioningEnabled: true),
                                        destination: destination(), routingDestination: MapPoint(x: 0, y: 0))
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

@Test(arguments: [NavigationSession.State.started, .tracking, .paused, .deviated, .rerouting],
      [EndpointType.indoorRoom, .outdoorPoint])
func manualArrivalWorksThroughoutStartedTrips(state: NavigationSession.State, type: EndpointType) throws {
    var session = try NavigationSession(baselineRouteID: "R0", firstLeg: .outdoor(positioningEnabled: true),
                                        destination: destination(type), routingDestination: MapPoint(x: 0, y: 0))
    try session.start()
    if state == .tracking || state == .deviated {
        try session.gpsFix(accuracyM: 1, distanceToLegM: 0)
    }
    if state == .deviated { try session.reportOffRoute() }
    if state == .paused { try session.pause() }
    if state == .rerouting { try session.requestReroute() }
    try session.arrive(by: .userArrived)
    #expect(session.state == .arrived)
    #expect(session.arrivalResult?.destination.type == type)
}

@Test(arguments: [NavigationSession.IndoorPositioningMode.manual, .suggest, .automatic],
      [EndpointType.indoorRoom, .outdoorPoint])
func indoorSignalRequiresIndoorDestinationAndAutomaticMode(mode: NavigationSession.IndoorPositioningMode,
                                                          type: EndpointType) throws {
    var session = try NavigationSession(baselineRouteID: "R0", firstLeg: .indoor(positioningEnabled: true),
                                        destination: destination(type), routingDestination: MapPoint(x: 0, y: 0), indoorPositioningMode: mode)
    try session.start()
    if type == .indoorRoom {
        for time in 0...6 { try gps(&session, Double(time)) }
        #expect(session.state == .started)
    }
    try session.indoorArrivalSignal()
    #expect(session.state == (type == .indoorRoom && mode == .automatic ? .arrived : .started))
}

@Test func unverifiedArrivalCannotBypassRulesAndCancellationHasNoHint() throws {
    var session = try NavigationSession(baselineRouteID: "R0", firstLeg: .outdoor(positioningEnabled: true),
                                        destination: destination(), routingDestination: MapPoint(x: 0, y: 0))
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

@Test(arguments: [EndpointType.indoorRoom, .outdoorPoint])
func repeatedAndCompetingSignalsRecordOneArrival(type: EndpointType) throws {
    var session = try NavigationSession(baselineRouteID: "R0", firstLeg: .outdoor(positioningEnabled: true),
                                        destination: destination(type), routingDestination: MapPoint(x: 0, y: 0), indoorPositioningMode: .automatic)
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
    let graph = outdoorGraph()
    let entrance = ResolvedEndpoint(type: .outdoorPoint,
        endpoint: Endpoint(node: 5, building: "A", entranceEdgeID: 4), room: nil)
    let finder = try RouteSearch.build(graph).get()
    let path = try #require(finder.baselineRoute(from: Endpoint(node: 13), to: entrance.endpoint,
                                               constraints: Constraints()).path)
    var session = try NavigationSession(baselineRouteID: path.pathID, options: ["R1"],
        firstLeg: .outdoor(positioningEnabled: true), destination: entrance, routingDestination: path.destinationPoint)
    #expect(session.destinationPoint == MapPoint(x: 10, y: 0))
    try session.selectOption("R1")
    try session.start()
    try session.requestReroute()
    try session.rerouteSucceeded(routeID: "R2", firstLeg: .indoor(positioningEnabled: false))
    #expect(session.destination == entrance)
    for time in 0...5 { try gps(&session, Double(time), x: 25) }
    #expect(session.state == .arrived)
    #expect(session.arrivalResult?.destination.endpoint.entranceEdgeID == 4)
}

@Test func manualArrivalWinsOverLaterAutomaticSignals() throws {
    var session = try NavigationSession(baselineRouteID: "R0", firstLeg: .outdoor(positioningEnabled: true),
                                        destination: destination(), routingDestination: MapPoint(x: 0, y: 0))
    try session.start()
    for time in 0...4 { try gps(&session, Double(time)) }
    try session.arrive(by: .userArrived)
    try gps(&session, 5)
    try session.arrive(by: .userArrived)
    #expect(session.events.filter { $0.to == .arrived }.map(\.trigger) == [.userArrived])
}

@Test func indoorRuleSurvivesOutdoorRerouteAndModeChanges() throws {
    var session = try NavigationSession(baselineRouteID: "R0", firstLeg: .indoor(positioningEnabled: true),
        destination: destination(.indoorRoom), routingDestination: MapPoint(x: 0, y: 0), indoorPositioningMode: .automatic)
    try session.start()
    try session.pause()
    try session.indoorArrivalSignal()
    #expect(session.state == .paused)
    try session.resume()
    try session.requestReroute()
    try session.rerouteSucceeded(routeID: "R1", firstLeg: .outdoor(positioningEnabled: true))
    for time in 0...6 { try gps(&session, Double(time)) }
    #expect(session.state == .tracking)
    #expect(session.destination.type == .indoorRoom)
    session.indoorPositioningMode = .suggest
    try session.indoorArrivalSignal()
    #expect(session.state == .tracking)
    session.indoorPositioningMode = .automatic
    try session.indoorArrivalSignal()
    #expect(session.state == .arrived)
}

@Test func planningRequiresAFiniteFixedDestination() throws {
    #expect(throws: NavigationSession.SessionError.invalidOperation) {
        try NavigationSession(baselineRouteID: "R0", firstLeg: .outdoor(positioningEnabled: true),
            destination: destination(), routingDestination: MapPoint(x: .nan, y: 0))
    }
}

@Test func offPathRequestArrivesAtTheFixedRouteEndpointAfterRerouting() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let requested = ResolvedEndpoint(type: .outdoorPoint,
        endpoint: Endpoint(x: 16, y: 19, maxSnapDistanceM: 20), room: nil)
    let path = try #require(finder.baselineRoute(from: Endpoint(node: 13), to: requested.endpoint,
                                               constraints: Constraints()).path)
    #expect(path.destinationPoint == MapPoint(x: 16, y: 0))
    var session = try NavigationSession(baselineRouteID: path.pathID,
        firstLeg: .outdoor(positioningEnabled: true), destination: requested,
        routingDestination: path.destinationPoint)
    #expect(session.destination.endpoint.place == .point(x: 16, y: 19))
    try session.start()
    for time in [0.0, 2] {
        try session.arrivalGPS(point: path.destinationPoint, accuracyM: 20, sampledAt: time, receivedAt: time)
    }
    try session.requestReroute()
    let replacement = try #require(finder.reroute(from: Endpoint(node: 1),
        to: Endpoint(x: session.destinationPoint.x, y: session.destinationPoint.y),
        constraints: Constraints(), pickedLabels: []).path)
    try session.rerouteSucceeded(routeID: replacement.pathID, firstLeg: .outdoor(positioningEnabled: true))
    #expect(replacement.destinationPoint == path.destinationPoint)
    #expect(session.destinationPoint == path.destinationPoint)
    #expect(session.destination == requested)
    for time in [4.0, 4.999] {
        try session.arrivalGPS(point: path.destinationPoint, accuracyM: 20, sampledAt: time, receivedAt: time)
    }
    #expect(session.state == .tracking)
    try session.arrivalGPS(point: path.destinationPoint, accuracyM: 20, sampledAt: 5, receivedAt: 5)
    #expect(session.state == .arrived)
    #expect(session.events.filter { $0.to == .arrived }.count == 1)
    #expect(session.arrivalResult?.destination == requested)
}

@Test(arguments: [EndpointType.indoorRoom, .outdoorPoint])
func generatedArrivalInstructionDoesNotCompleteTrip(type: EndpointType) throws {
    let graph = outdoorGraph()
    let finder = try RouteSearch.build(graph).get()
    let destination = ResolvedEndpoint(type: type, endpoint: Endpoint(node: 1), room: nil)
    let path = try #require(finder.baselineRoute(from: Endpoint(node: 13), to: destination.endpoint,
                                               constraints: Constraints()).path)
    var session = try NavigationSession(baselineRouteID: path.pathID,
        firstLeg: .outdoor(positioningEnabled: true), destination: destination,
        routingDestination: path.destinationPoint)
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
