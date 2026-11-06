import Foundation
import MapStore
@testable import RouteFinder
import Testing

/// Compares content checksums rather than file bytes, because a build stamps its own package version.
@Test func theBundledMapMatchesAFreshBuild() throws {
    let bundled = try BundledMap.load().get()
    let built = try loadPackage(at: dataURL("A2B_PACKAGE")).get()
    #expect(bundled.checksum == built.checksum, "run app/RouteFinder/sync_map_assets.sh after rebuilding the map")
    let builtPlans = try dataURL("A2B_PACKAGE").deletingLastPathComponent().appending(path: "floorplans")
    for floor in bundled.floors {
        let url = try #require(BundledMap.floorplanURL(floor))
        #expect(try Data(contentsOf: url) == Data(contentsOf: builtPlans.appending(path: floor.floorplanImage)))
    }
    #expect(!BundledMap.attribution.isEmpty)
}

@Test func routeGeometryDrawsTheWalkFromASnappedStart() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let room = try #require(graph.directory.rooms.first { $0.roomID == "DOW-2114" })
    let start = MapPoint(x: 276498, y: 4685981)
    let destination = ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: room.nodeID), room: room)
    let origin = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: start.x, y: start.y, maxSnapDistanceM: 20), room: nil)
    let route = try NavigationSession.plan(origin: origin, destination: destination, constraints: none,
                                           positioning: .init(outdoor: false, indoor: false), search: search, now: .now).get().activeRoute
    #expect(route.geometry.map(\.edgeOccurrence) == Array(route.path.halfEdges.indices))
    #expect(try #require(route.geometry.first?.points.first) == route.path.originPoint)
    #expect(hypot(route.path.originPoint.x - start.x, route.path.originPoint.y - start.y) <= 20)

    // Each piece ends where the next begins, within the map's 1 cm snapping.
    for (a, b) in zip(route.geometry, route.geometry.dropFirst()) {
        let (end, next) = (try #require(a.points.last), try #require(b.points.first))
        #expect(hypot(end.x - next.x, end.y - next.y) < 0.02, "gap after occurrence \(a.edgeOccurrence)")
    }
    // The drawn line is as long as the route says it is.
    let drawn = route.geometry.reduce(0.0) { total, segment in
        total + zip(segment.points, segment.points.dropFirst()).reduce(0.0) { $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) }
    }
    #expect(abs(drawn - Double(route.path.metrics.distanceMM) / 1000) < 1)
    #expect(route.geometry.allSatisfy { !$0.points.isEmpty })
    #expect(Set(route.geometry.map(\.floorID)) == [nil, "GGBL-1", "DOW-2"])
}

@Test func geometryClipsBothEndsOfASingleSplitEdge() throws {
    let graph = outdoorGraph()
    let search = try RouteSearch.build(graph).get()
    let (a, b) = (MapPoint(x: 14, y: 0), MapPoint(x: 18, y: 0))
    let route = try NavigationSession.plan(
        origin: ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: a.x, y: a.y), room: nil),
        destination: ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: b.x, y: b.y), room: nil),
        constraints: none, positioning: .init(outdoor: false, indoor: false), search: search, now: .now).get().activeRoute
    #expect(route.geometry.count == 1)
    #expect(route.geometry[0].points == [a, b])
}
