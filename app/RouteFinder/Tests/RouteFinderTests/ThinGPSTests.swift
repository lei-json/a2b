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
    let walk = LocationFeed.simulatedWalk(along: session.activeRoute, startingAt: start)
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
    let walk = LocationFeed.simulatedWalk(along: session.activeRoute, startingAt: start, accuracyM: 50)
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
    let walk = LocationFeed.simulatedWalk(along: session.activeRoute, startingAt: start)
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
    let fix = try #require(LocationFeed.simulatedWalk(along: session.activeRoute, startingAt: start).dropFirst(50).first)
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

@Test func replayPlaysAWalkInOrderWithFreshTimestamps() async throws {
    let (session, _, _) = try trip()
    let walk = Array(LocationFeed.simulatedWalk(along: session.activeRoute, startingAt: start).prefix(5))
    var played: [LocationFix] = []
    let before = Date.now
    for await fix in LocationFeed.replay(walk, speed: 1000) { played.append(fix) }
    #expect(played.map(\.point) == walk.map(\.point))
    #expect(played.allSatisfy { $0.sampledAt >= before })
    let data = try JSONEncoder().encode(walk)
    #expect(try JSONDecoder().decode([LocationFix].self, from: data) == walk)
}
