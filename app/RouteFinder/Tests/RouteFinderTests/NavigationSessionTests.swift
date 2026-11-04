@testable import RouteFinder
import Testing

@Test func outdoorLifecycleRequiresAccurateNearbyFixAndLogsTriggers() throws {
    var session = NavigationSession(baselineRouteID: "R0", options: ["R1"],
                                    firstLeg: .outdoor(positioningEnabled: true))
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
    var session = NavigationSession(baselineRouteID: "R0", firstLeg: .indoor(positioningEnabled: false))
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
    var session = NavigationSession(baselineRouteID: "R0", firstLeg: .indoor(positioningEnabled: true))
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
    var session = NavigationSession(baselineRouteID: "R0", firstLeg: .indoor(positioningEnabled: false))
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try session.arrive(by: .go) }
    #expect(session.state == .planned)
    #expect(throws: NavigationSession.SessionError.invalidOperation) { try session.advanceStep() }
    #expect(session.state == .planned)
}

@Test func outdoorManualModeUsesStepsUntilLegEnds() throws {
    var session = NavigationSession(baselineRouteID: "R0", firstLeg: .outdoor(positioningEnabled: false))
    try session.start()
    #expect(!session.positioningRuns)
    try session.advanceStep()
    #expect(session.state == .started)
    #expect(session.stepIndex == 1)
}
