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
