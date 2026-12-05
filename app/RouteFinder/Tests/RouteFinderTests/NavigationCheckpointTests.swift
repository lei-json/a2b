import Foundation
@testable import RouteFinder
import Testing

private let checkpointTime = Date(timeIntervalSinceReferenceDate: 0)

private func checkpointTrip(from endpoint: ResolvedEndpoint, outdoorGPS: Bool = false) throws -> (NavigationSession, RouteSearch) {
    let search = try RouteSearch.build(reroutingGraph()).get()
    let destination = ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 15), room: nil)
    let session = try NavigationSession.plan(origin: endpoint, destination: destination, constraints: .init(),
                                              positioning: .init(outdoor: outdoorGPS, indoor: false),
                                              search: search, now: checkpointTime).get()
    return (session, search)
}

private func restoredCheckpoint(_ session: NavigationSession) throws -> NavigationSession {
    let data = try JSONEncoder().encode(try #require(session.checkpoint()))
    let checkpoint = try JSONDecoder().decode(NavigationSession.Checkpoint.self, from: data)
    return try #require(NavigationSession.restore(checkpoint))
}

@Test func checkpointPreservesManualProgressAndBlockedSpans() throws {
    let origin = ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 3), room: nil)
    var (session, search) = try checkpointTrip(from: origin)
    let preview = try restoredCheckpoint(session)
    #expect(preview.state == .planned)
    try session.start()
    try session.advanceStep()
    let edge = try #require(session.activeRoute.path.halfEdges.first { half in
        search.graph.edges.contains { $0.edgeID == half.edgeID && $0.kind == .corridor }
    })
    #expect(try session.reportUnavailable(.edges([edge.edgeID]), origin: nil, now: checkpointTime, search: search)
            == .keptRoute(.noKnownOrigin))
    try session.pause()

    var restored = try restoredCheckpoint(session)
    #expect(restored.id == session.id)
    #expect(restored.activeRoute == session.activeRoute)
    #expect(restored.routeHistory == session.routeHistory)
    #expect(restored.stepIndex == session.stepIndex)
    #expect(restored.leg == session.leg)
    #expect(restored.currentInstruction == session.currentInstruction)
    #expect(restored.constraints == session.constraints)
    #expect(restored.spanTravel == session.spanTravel)
    #expect(restored.activeRouteBlocked)
    #expect(restored.state == .started)
    #expect(!restored.isHeld(at: checkpointTime))
    #expect(restored.events.last?.trigger == .resumed)
    try restored.cancel()
    #expect(restored.checkpoint() == nil)
}

@Test func outdoorCheckpointRequiresFreshPositioning() throws {
    let origin = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: 16, y: 1), room: nil)
    var (session, _) = try checkpointTrip(from: origin, outdoorGPS: true)
    try session.start()
    try session.gpsFix(accuracyM: 5, distanceToLegM: 1)
    try session.reportOffRoute(now: checkpointTime)

    var restored = try restoredCheckpoint(session)
    #expect(restored.state == .started)
    #expect(restored.positioningRuns)
    #expect(restored.activeRoute == session.activeRoute)
    #expect(restored.destinationPoint == session.destinationPoint)
    try restored.gpsFix(accuracyM: 5, distanceToLegM: 1)
    #expect(restored.state == .tracking)
}

@Test func checkpointPreservesTheRerouteAndTheOriginalRouteChoice() throws {
    let start = ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 3), room: nil)
    let rerouteOrigin = ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 11), room: nil)
    var (session, search) = try checkpointTrip(from: start)
    let baseline = session.activeRoute
    session.attachOptions(offeredPaths: [], baselineLabels: [.allIndoor], now: checkpointTime, search: search)
    try session.start()
    let reroute = try session.rerouteFromHere(origin: rerouteOrigin, now: checkpointTime, search: search)
    guard case .switched(let route) = reroute else {
        Issue.record("Expected a route from the new room.")
        return
    }

    let restored = try restoredCheckpoint(session)
    #expect(restored.activeRoute == route)
    #expect(restored.routeHistory == [baseline, route])
    #expect(restored.selectedPathID == baseline.path.pathID)
    #expect(restored.pickedLabels.contains(.allIndoor))
}

@Test func checkpointRejectsInvalidProgressBeforeAccessingInstructions() throws {
    let origin = ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: 3), room: nil)
    var (session, _) = try checkpointTrip(from: origin)
    try session.start()
    let data = try JSONEncoder().encode(try #require(session.checkpoint()))
    var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    fields["stepIndex"] = session.activeRoute.instructions.count
    let damaged = try JSONSerialization.data(withJSONObject: fields)
    let checkpoint = try JSONDecoder().decode(NavigationSession.Checkpoint.self, from: damaged)
    #expect(NavigationSession.restore(checkpoint) == nil)
}
