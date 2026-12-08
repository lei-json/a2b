import Foundation
import MapStore
@testable import RouteFinder
import Testing

private func resolverGraph(missingOutline: Bool = false, crs: String = "EPSG:32617") -> MapGraph {
    let base = outdoorGraph()
    let rooms = [
        Room(roomID: "A-101", buildingID: "A", floorID: "A-1", number: "101", nodeID: 3),
        Room(roomID: "A-101A", buildingID: "A", floorID: "A-1", number: "101A", nodeID: 3, suiteParent: "A-101"),
        Room(roomID: "B-101", buildingID: "B", floorID: "B-1", number: "101", nodeID: 15)
    ]
    let buildings = [
        Building(buildingID: "A", name: "Alpha Hall", footprint: missingOutline ? nil : "-10 30;10 30;10 50;-10 50;-10 30", indoorMapped: true),
        Building(buildingID: "B", name: "Beta", footprint: "0 30;20 30;20 50;0 50;0 30", indoorMapped: true),
        Building(buildingID: "C", name: "Gamma", footprint: "100 100;110 100;110 110;100 110;100 100", indoorMapped: false)
    ]
    return MapGraph(nodes: base.nodes, edges: base.edges, floors: base.floors, landings: base.landings,
        checksum: base.checksum, directory: MapDirectory(buildings: buildings,
            names: [BuildingName(key: "alphahall", buildingID: "A"), BuildingName(key: "gamma", buildingID: "C")],
            rooms: rooms, aliases: [RoomAlias(key: "special", roomID: "A-101"),
                RoomAlias(key: "collision", roomID: "A-101"), RoomAlias(key: "collision", roomID: "B-101")]), crs: crs)
}

private func makeResolver(_ graph: MapGraph = resolverGraph()) throws -> EndpointResolver {
    EndpointResolver(graph: graph, search: try RouteSearch.build(graph).get())
}

@Test func endpointResolverAliasesAndOrders() throws {
    let resolver = try makeResolver()
    for text in ["A-101", "Room Alpha Hall 101", "101 rm Alpha Hall", "ＳＰＥＣＩＡＬ", "special"] {
        guard case .resolved(let result) = resolver.resolve(text: text) else { Issue.record("unresolved \(text)"); continue }
        #expect(result.type == .indoorRoom)
        #expect(result.room?.roomID == "A-101")
        #expect(result.endpoint == Endpoint(node: 3))
    }
    #expect(EndpointResolver.aliasKey("storm room RM G.G-B") == "stormggb")
    #expect(resolver.resolve(text: "unknown") == .notFound)
    #expect(resolver.resolve(text: "Alpha Hall 999") == .notFound)
    #expect(resolver.resolve(text: "") == .notFound)
}

@Test func endpointResolverNeverChoosesAmbiguousRoom() throws {
    let resolver = try makeResolver()
    for text in ["101", "collision"] {
        guard case .candidates(let rooms) = resolver.resolve(text: text) else { Issue.record("chose \(text)"); continue }
        #expect(rooms.map(\.roomID) == ["A-101", "B-101"])
    }
    guard case .candidates(let rooms) = resolver.resolve(text: "101", other: MapPoint(x: 35, y: 0)) else {
        Issue.record("expected candidates"); return
    }
    #expect(rooms.first?.roomID == "B-101")
    let base = resolverGraph()
    let many = (0..<12).map { Room(roomID: "A-\($0)", buildingID: "A", floorID: "A-1", number: "\($0)", nodeID: 3) }
    let graph = MapGraph(nodes: base.nodes, edges: base.edges, floors: base.floors, landings: base.landings,
                         checksum: base.checksum, directory: MapDirectory(rooms: many, aliases: many.map { RoomAlias(key: "shared", roomID: $0.roomID) }))
    guard case .candidates(let capped) = try makeResolver(graph).resolve(text: "shared") else {
        Issue.record("expected capped candidates"); return
    }
    #expect(capped.count == 8)
    #expect(capped.map(\.roomID) == many.map(\.roomID).sorted().prefix(8).map { $0 })
}

@Test func endpointResolverSuitesAndBuildingFailures() throws {
    let resolver = try makeResolver()
    guard case .resolved(let suite) = resolver.resolve(text: "Alpha Hall 101A") else {
        Issue.record("suite unresolved"); return
    }
    #expect(suite.room?.roomID == "A-101A")
    #expect(suite.room?.suiteParent == "A-101")
    #expect(suite.endpoint == Endpoint(node: 3))
    #expect(resolver.resolve(text: "Alpha Hall") == .unresolved(.startingPointRequired))
    #expect(resolver.resolve(text: "B") == .unresolved(.startingPointRequired))
    #expect(resolver.resolve(text: "Gamma 2160") == .unresolved(.startingPointRequired))
    #expect(resolver.resolve(text: "Gamma") == .unresolved(.startingPointRequired))
    #expect(resolver.resolve(roomID: "absent") == .notFound)
}

@Test func endpointResolverOutlineThresholdsAndMissingData() throws {
    let resolver = try makeResolver()
    #expect(resolver.resolve(point: MapPoint(x: -5, y: 40)) == .selectRoom(buildingIDs: ["A", "B"]))
    #expect(resolver.resolve(point: MapPoint(x: -10, y: 20)) == .selectRoom(buildingIDs: ["A"]))
    #expect(resolver.resolve(point: MapPoint(x: 5, y: 40)) == .selectRoom(buildingIDs: ["A", "B"]))
    guard case .resolved = resolver.resolve(point: MapPoint(x: 20, y: 19.999)) else {
        Issue.record("point beyond the 10 m building buffer did not resolve outdoors"); return
    }
    #expect(try makeResolver(resolverGraph(missingOutline: true)).resolve(point: MapPoint(x: 20, y: 0))
            == .unresolved(.outlinesUnavailable))
    #expect(resolver.resolve(point: MapPoint(x: .nan, y: 0)) == .unresolved(.invalidCoordinates))
    #expect(resolver.resolve(latitude: 100, longitude: 0) == .unresolved(.invalidCoordinates))
    #expect(try makeResolver(resolverGraph(crs: "EPSG:4326")).resolve(latitude: 42.29, longitude: -83.72)
            == .unresolved(.unsupportedCRS))
}

@Test func endpointResolverOutdoorSnappingAndRouting() throws {
    let graph = resolverGraph()
    let search = try RouteSearch.build(graph).get()
    let resolver = EndpointResolver(graph: graph, search: search)
    guard case .resolved(let outdoor) = resolver.resolve(point: MapPoint(x: -10, y: 0)) else {
        Issue.record("20 m boundary rejected"); return
    }
    #expect(outdoor.type == .outdoorPoint)
    #expect(outdoor.room == nil)
    #expect(outdoor.endpoint.maxSnapDistanceM == 20)
    #expect(search.baselineRoute(from: outdoor.endpoint, to: Endpoint(node: 3), constraints: Constraints()).path != nil)
    #expect(resolver.resolve(point: MapPoint(x: -10.01, y: 0)) == .unresolved(.noOutdoorPathNearby))
    guard case .resolved = resolver.resolve(point: MapPoint(x: -10, y: 0), constraints: Constraints(stepFree: true)) else {
        Issue.record("step-free snap rejected"); return
    }
    #expect(search.baselineRoute(from: Endpoint(x: 20, y: -100, maxSnapDistanceM: 20),
        to: Endpoint(node: 3), constraints: Constraints()) == .unresolvedEndpoint)
    #expect(search.buildingEndpoint("A").building == "A")
}

// Reference values generated with pyproj Transformer.from_crs(4326, 32617, always_xy=True).
@Test(arguments: [(42.29, -83.72, 275753.66807231196, 4685558.464020706),
                  (42.28, -83.74, 274068.9206748118, 4684500.906994122),
                  (42.31, -83.69, 278297.37604389887, 4687700.756310452)])
func endpointResolverCoordinateProjection(latitude: Double, longitude: Double, x: Double, y: Double) throws {
    let point = try #require(MapPoint.location(latitude: latitude, longitude: longitude))
    #expect(hypot(point.x - x, point.y - y) < 0.01)
}

@Test func endpointResolverMissingSuiteLocationAndInvalidOutline() throws {
    let base = resolverGraph()
    let missing = Room(roomID: "A-999A", buildingID: "A", floorID: "A-1", number: "999A", nodeID: 3,
                       suiteParent: "A-999")
    let privateRoom = Room(roomID: "A-100", buildingID: "A", floorID: "A-1", number: "100", nodeID: 3, isPrivate: true)
    let graph = MapGraph(nodes: base.nodes, edges: base.edges, floors: base.floors, landings: base.landings,
        checksum: base.checksum, directory: MapDirectory(buildings: base.directory.buildings, rooms: [missing, privateRoom]))
    let resolver = try makeResolver(graph)
    #expect(resolver.resolve(roomID: missing.roomID) == .unresolved(.roomLocationUnavailable))
    guard case .resolved(let result) = resolver.resolve(roomID: privateRoom.roomID) else {
        Issue.record("private room unresolved"); return
    }
    #expect(result.endpoint.isPrivateRoom)
    #expect(outline("invalid") == nil)
    #expect(outline("0 0;1 0;1 1;nan 0") == nil)
    #expect(resolver.resolve(text: "A 999") == .notFound)
}

@Test func endpointResolverGPSUsesBuildingProtection() throws {
    let base = resolverGraph()
    let building = Building(buildingID: "A", name: "Alpha", footprint:
        "275750 4685550;275760 4685550;275760 4685560;275750 4685560;275750 4685550", indoorMapped: true)
    let graph = MapGraph(nodes: base.nodes, edges: base.edges, floors: base.floors, landings: base.landings,
        checksum: base.checksum, directory: MapDirectory(buildings: [building], rooms: base.directory.rooms))
    #expect(try makeResolver(graph).resolve(latitude: 42.29, longitude: -83.72) == .selectRoom(buildingIDs: ["A"]))
}

@Test func endpointResolverSnappingFallbackStaysBounded() throws {
    let base = outdoorGraph()
    let edges = base.edges.map { edge in
        Edge(edgeID: edge.edgeID, fromNode: edge.fromNode, toNode: edge.toNode, kind: edge.kind,
             transitionType: edge.transitionType, refID: edge.refID, lengthM: edge.lengthM, access: edge.access,
             stepFree: false, minClearWidthM: edge.minClearWidthM, entry: edge.entry, covered: edge.covered,
             widthM: edge.widthM, name: edge.name, shape: edge.shape, startBearingDeg: edge.startBearingDeg,
             endBearingDeg: edge.endBearingDeg, exitOnly: edge.exitOnly)
    }
    let graph = MapGraph(nodes: base.nodes, edges: edges, floors: base.floors, landings: base.landings, checksum: base.checksum)
    let search = try RouteSearch.build(graph).get()
    let filter = Filter(stepFree: true, minWidthM: nil, blocked: [])
    #expect(search.locate(Endpoint(x: -10, y: 0, maxSnapDistanceM: 20), starts: true, filter) != nil)
    #expect(search.locate(Endpoint(x: -10.0001, y: 0, maxSnapDistanceM: 20), starts: true, filter) == nil)
    #expect(search.baselineRoute(from: Endpoint(x: -10, y: 0, maxSnapDistanceM: 20), to: Endpoint(node: 3),
                               constraints: Constraints(stepFree: true)) == .noRouteUnderConstraints([.stepFree]))
}

@Test func endpointResolverRoomAndBuildingConflicts() throws {
    let base = resolverGraph()
    let graph = MapGraph(nodes: base.nodes, edges: base.edges, floors: base.floors, landings: base.landings,
        checksum: base.checksum, directory: MapDirectory(buildings: base.directory.buildings, names: base.directory.names,
            rooms: base.directory.rooms, aliases: base.directory.aliases + [
                RoomAlias(key: "alphahall", roomID: "B-101"), RoomAlias(key: "b", roomID: "A-101"),
                RoomAlias(key: "beta", roomID: "A-101"), RoomAlias(key: "alphahall", roomID: "A-101A")]))
    let resolver = try makeResolver(graph)
    #expect(resolver.resolve(text: "Room Alpha Hall") == .ambiguous(
        rooms: base.directory.rooms.filter { $0.roomID == "A-101A" || $0.roomID == "B-101" }, buildingIDs: ["A"]))
    for text in ["B", "Beta"] {
        #expect(resolver.resolve(text: text) == .ambiguous(rooms: [base.directory.rooms[0]], buildingIDs: ["B"]))
    }
    guard case .resolved(let chosen) = resolver.resolve(roomID: "B-101") else {
        Issue.record("explicit room choice should still resolve"); return
    }
    #expect(chosen.room?.roomID == "B-101")
}

@Test func endpointResolverUsesConverterRoomNumberRules() throws {
    let source = try String(contentsOf: repositoryRoot.appending(path: "tools/convert/a2b_convert/validate.py"), encoding: .utf8)
    #expect(source.contains("ROOM_NUMBER = re.compile(r\"\(EndpointResolver.roomNumberPattern)\")"))
    let resolver = try makeResolver()
    for number in ["A101", "a101", "101A", "A-101", "1234567890", "A"] {
        #expect(EndpointResolver.validRoomNumber(number))
        for text in ["Gamma \(number)", "\(number) Gamma", "rm Gamma \(number)"] {
            #expect(resolver.resolve(text: text) == .unresolved(.startingPointRequired))
        }
    }
    for number in ["2160!", "A_101", "A/101", "12345678901", "12345-67890"] {
        #expect(!EndpointResolver.validRoomNumber(number))
        #expect(resolver.resolve(text: "Gamma \(number)") == .notFound)
        #expect(resolver.resolve(text: "\(number) Gamma") == .notFound)
    }
    let base = resolverGraph()
    let letterRoom = Room(roomID: "A-A101", buildingID: "A", floorID: "A-1", number: "A101", nodeID: 3)
    let graph = MapGraph(nodes: base.nodes, edges: base.edges, floors: base.floors, landings: base.landings,
        checksum: base.checksum, directory: MapDirectory(buildings: base.directory.buildings, names: base.directory.names,
                                                        rooms: base.directory.rooms + [letterRoom]))
    for text in ["Alpha Hall A101", "A101 Alpha Hall"] {
        guard case .resolved(let result) = try makeResolver(graph).resolve(text: text) else {
            Issue.record("letter-prefixed room unresolved: \(text)"); continue
        }
        #expect(result.room == letterRoom)
    }
}

@Test func endpointResolverNoEmptyRoomPicker() throws {
    let resolver = try makeResolver()
    // CX-A2: Gamma has no indoor map, so a point by it is someone outdoors; it gets no picker and, with no path near, no start.
    for point in [MapPoint(x: 105, y: 105), MapPoint(x: 105, y: 90)] {
        #expect(resolver.resolve(point: point) == .unresolved(.noOutdoorPathNearby))
    }
    let base = resolverGraph()
    let graph = MapGraph(nodes: base.nodes, edges: base.edges, floors: base.floors, landings: base.landings,
        checksum: base.checksum, directory: MapDirectory(buildings: base.directory.buildings,
                                                        rooms: base.directory.rooms.filter { $0.buildingID == "A" }))
    #expect(try makeResolver(graph).resolve(point: MapPoint(x: 5, y: 40)) == .selectRoom(buildingIDs: ["A"]))
    let empty = MapGraph(nodes: base.nodes, edges: base.edges, floors: base.floors, landings: base.landings,
        checksum: base.checksum, directory: MapDirectory(buildings: base.directory.buildings))
    #expect(try makeResolver(empty).resolve(point: MapPoint(x: 5, y: 40)) == .unresolved(.noSelectableRooms))
}

@Test func endpointResolverDeepInteriorAndConcaveOutline() throws {
    let base = resolverGraph()
    for ring in ["-100 -100;100 -100;100 100;-100 100;-100 -100",
                 "-100 -100;100 -100;100 -50;-50 -50;-50 100;-100 100;-100 -100"] {
        let building = Building(buildingID: "A", name: "Alpha", footprint: ring, indoorMapped: true)
        let graph = MapGraph(nodes: base.nodes, edges: base.edges, floors: base.floors, landings: base.landings,
            checksum: base.checksum, directory: MapDirectory(buildings: [building], rooms: base.directory.rooms))
        let resolver = try makeResolver(graph)
        let point = ring.hasPrefix("-100 -100;100 -100;100 100") ? MapPoint(x: 20, y: 0) : MapPoint(x: -75, y: 0)
        #expect(resolver.resolve(point: point) == .selectRoom(buildingIDs: ["A"]))
        if point.x == -75 {
            #expect(resolver.resolve(point: MapPoint(x: -40, y: 0)) == .selectRoom(buildingIDs: ["A"]))
            guard case .resolved(let result) = resolver.resolve(point: MapPoint(x: 20, y: 0)) else {
                Issue.record("concave cutout incorrectly treated as inside the building"); continue
            }
            #expect(result.type == .outdoorPoint)
        }
    }
}

@Test func endpointResolverGPSToOutdoorRoute() throws {
    let base = resolverGraph()
    let dx = 275734.0, dy = 4685559.0
    func translate(_ shape: String) -> String {
        shape.split(separator: ";").map { pair in
            let xy = pair.split(separator: " ").map { Double($0)! }
            return "\(xy[0] + dx) \(xy[1] + dy)"
        }.joined(separator: ";")
    }
    let nodes = base.nodes.map {
        Node(nodeID: $0.nodeID, kind: $0.kind, floorID: $0.floorID, level: $0.level, x: $0.x + dx, y: $0.y + dy, refID: $0.refID)
    }
    let edges = base.edges.map { e in
        Edge(edgeID: e.edgeID, fromNode: e.fromNode, toNode: e.toNode, kind: e.kind, transitionType: e.transitionType,
             refID: e.refID, lengthM: e.lengthM, access: e.access, stepFree: e.stepFree, minClearWidthM: e.minClearWidthM,
             entry: e.entry, covered: e.covered, widthM: e.widthM, name: e.name, shape: translate(e.shape),
             startBearingDeg: e.startBearingDeg, endBearingDeg: e.endBearingDeg, exitOnly: e.exitOnly)
    }
    let buildings = base.directory.buildings.map {
        Building(buildingID: $0.buildingID, name: $0.name, footprint: translate($0.footprint!), indoorMapped: $0.indoorMapped)
    }
    let graph = MapGraph(nodes: nodes, edges: edges, floors: base.floors, landings: base.landings, checksum: base.checksum,
        directory: MapDirectory(buildings: buildings, rooms: base.directory.rooms))
    let search = try RouteSearch.build(graph).get()
    let resolver = EndpointResolver(graph: graph, search: search)
    guard case .resolved(let origin) = resolver.resolve(latitude: 42.29, longitude: -83.72),
          case .resolved(let destination) = resolver.resolve(roomID: "A-101") else {
        Issue.record("GPS or room failed to resolve"); return
    }
    #expect(origin.type == .outdoorPoint)
    #expect(origin.endpoint.maxSnapDistanceM == 20)
    let path = try #require(search.baselineRoute(from: origin.endpoint, to: destination.endpoint, constraints: Constraints()).path)
    #expect(path.nodeIDs.last == 3)
    #expect(path.nodeIDs.first.map { $0 < 0 } == true)
}

@Test func endpointResolverDestinationRerouteAndExclusionLimits() throws {
    let search = try RouteSearch.build(outdoorGraph()).get()
    let near = Endpoint(x: -10, y: 0, maxSnapDistanceM: 20)
    let far = Endpoint(x: -10.0001, y: 0, maxSnapDistanceM: 20)
    let room = Endpoint(node: 15)
    #expect(search.baselineRoute(from: room, to: near, constraints: Constraints()).path != nil)
    #expect(search.baselineRoute(from: room, to: far, constraints: Constraints()) == .unresolvedEndpoint)
    #expect(search.reroute(from: near, to: room, constraints: Constraints(), pickedLabels: []).path != nil)
    #expect(search.reroute(from: far, to: room, constraints: Constraints(), pickedLabels: []) == .unresolvedEndpoint)
    #expect(search.reroute(from: room, to: far, constraints: Constraints(), pickedLabels: []) == .unresolvedEndpoint)
    let excluded = Constraints(excludedEdges: Array(17...23))
    #expect(search.baselineRoute(from: room, to: far, constraints: excluded) == .unresolvedEndpoint)
    #expect(search.reroute(from: far, to: room, constraints: excluded, pickedLabels: []) == .unresolvedEndpoint)
    #expect(search.baselineRoute(from: room, to: Endpoint(x: 20, y: -4, maxSnapDistanceM: 20),
                                constraints: excluded) == .blockedByExclusions)
    #expect(search.baselineRoute(from: room, to: Endpoint(x: -10.0001, y: 0), constraints: Constraints()).path != nil)
    #expect(search.buildingEndpoint("A").place == .nodes(starts: [5, 7], goals: [5, 7]))
    #expect(search.buildingEndpoint("B").place == .nodes(starts: [8, 13, 18], goals: [8, 13]))
}

@Test func roomWithTwoDoorsRoutesToTheNearerOne() throws {
    let base = resolverGraph()
    let secondDoor = Node(nodeID: 29, kind: .room, floorID: "B-1", level: 1, x: 22, y: 5, refID: "B-101")
    let spur = try base.edge(10).with(edgeID: 29, toNode: 29)
    let graph = MapGraph(nodes: base.nodes + [secondDoor], edges: base.edges + [spur], floors: base.floors,
                         landings: base.landings, checksum: base.checksum, directory: base.directory, crs: base.crs)
    let resolver = try makeResolver(graph)
    guard case .resolved(let result) = resolver.resolve(roomID: "B-101") else { Issue.record("unresolved"); return }
    #expect(result.endpoint == Endpoint(starts: [15, 29], goals: [15, 29], building: nil))
    let path = try #require(resolver.search.baselineRoute(from: Endpoint(node: 3), to: result.endpoint,
                                                           constraints: Constraints()).path)
    #expect(path.nodeIDs.last == 29)
    #expect(path.instructions(in: graph).last?.text == "Arrive at room 101")
}

@Test func gpsStartUsesAccuracyAndTheBuildingBoundary() throws {
    let graph = reroutingGraph()
    let resolver = try makeResolver(graph)
    let outside = MapPoint(x: 9.1, y: 0)
    let now = Date(timeIntervalSinceReferenceDate: 1000)
    func resolve(_ point: MapPoint, accuracy: Double = 20) -> EndpointResolution {
        resolver.resolve(fix: LocationFix(point: point, accuracyM: accuracy, sampledAt: now))
    }

    guard case .resolved(let endpoint) = resolve(outside) else {
        Issue.record("An accurate fix just outside a wall should be accepted")
        return
    }
    #expect(endpoint.type == .outdoorPoint)
    #expect(endpoint.endpoint.maxSnapDistanceM == 20)
    #expect(resolver.resolve(point: outside) == .selectRoom(buildingIDs: ["A"]))
    for accuracy in [20.001, -1, .nan, .infinity] {
        #expect(resolve(outside, accuracy: accuracy) == .unresolved(.inaccurateFix))
    }
    for x in [5.0, 9.0] {
        #expect(resolve(MapPoint(x: x, y: 0)) == .selectRoom(buildingIDs: ["A"]))
    }
    #expect(resolve(MapPoint(x: .nan, y: 0)) == .unresolved(.invalidCoordinates))
    #expect(resolve(MapPoint(x: 20, y: 50)) == .unresolved(.noOutdoorPathNearby))
}
