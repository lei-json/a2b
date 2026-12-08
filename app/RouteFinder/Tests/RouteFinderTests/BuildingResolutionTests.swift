import MapStore
@testable import RouteFinder
import Testing

private func entranceGraph(detour: Bool = false, indoorApproach: Bool = false, equal: Bool = false,
                           stepFree: Bool = true, exitOnly: Bool = false, isolated: Bool = false,
                           indoorMapped: Bool = true, reverse: Bool = false, oneWay: Bool = false) -> MapGraph {
    let secondDistance = equal ? 10.0 : 12.0
    let nodes: [Node] = [
        Node(nodeID: 1, kind: .junction, floorID: nil, level: nil, x: 0, y: 0, refID: nil),
        Node(nodeID: 2, kind: .entrance, floorID: "B-1", level: 1, x: 10, y: 0, refID: "B-E-1"),
        Node(nodeID: 3, kind: .entrance, floorID: "B-1", level: 1, x: 0, y: secondDistance, refID: "B-E-2"),
        Node(nodeID: 4, kind: .attach, floorID: "B-1", level: 1, x: 10, y: 0, refID: nil),
        Node(nodeID: 5, kind: .attach, floorID: "B-1", level: 1, x: 0, y: secondDistance, refID: nil),
        Node(nodeID: 6, kind: .junction, floorID: nil, level: nil, x: 5, y: -5, refID: nil)
    ]
    func edge(_ id: Int, _ from: Int, _ to: Int, _ kind: Edge.Kind, _ length: Double,
              shape: String = "", stepFree: Bool = true, exitOnly: Bool = false) -> Edge {
        Edge(edgeID: id, fromNode: from, toNode: to, kind: kind,
             transitionType: kind == .transition ? .entrance : nil, refID: nil, lengthM: length,
             access: .public, stepFree: stepFree, minClearWidthM: 0.8, entry: .open, covered: true,
             widthM: 2, name: nil, shape: shape, startBearingDeg: nil, endBearingDeg: nil, exitOnly: exitOnly)
    }
    let approaches = isolated ? [] : [
        edge(1, 1, indoorApproach ? 4 : 2, indoorApproach ? .corridor : .entranceLink,
             detour ? 30 : 10, shape: detour ? "0 0;0 -10;10 -10;10 0" : "0 0;10 0", exitOnly: oneWay),
        edge(2, 1, 3, .entranceLink, secondDistance, shape: "0 0;0 \(secondDistance)"),
        edge(3, 1, 6, .outdoor, 7.2, shape: "0 0;5 -5"),
        edge(4, 6, 2, .entranceLink, 7.2, shape: "5 -5;10 0")
    ]
    // The extra approach supplies alternatives without changing the shortest direct route.
    let edges = approaches + [
        edge(10, 4, 2, .transition, 0, stepFree: stepFree, exitOnly: exitOnly),
        edge(11, 5, 3, .transition, 0)
    ]
    return MapGraph(nodes: reverse ? nodes.reversed() : nodes, edges: reverse ? edges.reversed() : edges,
        floors: [Floor(floorID: "B-1", buildingID: "B", label: "1", level: 1, floorHeightM: 4,
                       floorplanImage: "", imageLeft: 0, imageBottom: 0, imageRight: 10, imageTop: 12)],
        landings: [], checksum: "entrance-selection",
        directory: MapDirectory(buildings: [Building(buildingID: "B", name: "Beta", footprint: nil,
                                                      indoorMapped: indoorMapped)],
            names: [BuildingName(key: "beta", buildingID: "B")],
            rooms: [Room(roomID: "B-101", buildingID: "B", floorID: "B-1", number: "101", nodeID: 999)],
            aliases: [RoomAlias(key: "special", roomID: "B-101")]))
}

private func entranceResolver(_ graph: MapGraph) throws -> (EndpointResolver, RouteSearch) {
    let search = try RouteSearch.build(graph).get()
    return (EndpointResolver(graph: graph, search: search), search)
}

private func selectedEntrance(_ result: EndpointResolution) throws -> ResolvedEndpoint {
    guard case .resolved(let endpoint) = result else {
        Issue.record("Expected selected entrance, received \(result)")
        throw EntranceTestError.unresolved
    }
    return endpoint
}

private enum EntranceTestError: Error { case unresolved }

@Test func buildingSelectionUsesWalkedDistanceInsteadOfStraightLine() throws {
    let (resolver, _) = try entranceResolver(entranceGraph(detour: true))
    let selected = try selectedEntrance(resolver.resolve(text: "Beta", from: Endpoint(node: 1)))
    #expect(selected.endpoint.place == .nodes(starts: [3], goals: [3]))
    #expect(selected.type == .outdoorPoint)
    #expect(!selected.noIndoorDirections)
}

@Test func buildingSelectionUsesWalkedDistanceInsteadOfFastestTime() throws {
    let (resolver, search) = try entranceResolver(entranceGraph(indoorApproach: true))
    let origin = Endpoint(node: 1)
    let fastest = try #require(search.baselineRoute(from: origin,
        to: Endpoint(starts: [2, 3], goals: [2, 3], building: nil), constraints: Constraints()).path)
    #expect(fastest.nodeIDs.last == 3)
    let selected = try selectedEntrance(resolver.resolve(text: "Beta", from: origin))
    #expect(selected.endpoint.place == .nodes(starts: [2], goals: [2]))
}

@Test func buildingSelectionChecksDoorRestrictionsOutsideTheDoor() throws {
    let origin = Endpoint(node: 1)
    for graph in [entranceGraph(stepFree: false), entranceGraph(exitOnly: true)] {
        let (resolver, _) = try entranceResolver(graph)
        let selected = try selectedEntrance(resolver.resolve(text: "Beta", from: origin,
                                                              constraints: Constraints(stepFree: true)))
        #expect(selected.endpoint.place == .nodes(starts: [3], goals: [3]))
    }
    let (resolver, _) = try entranceResolver(entranceGraph())
    for constraints in [Constraints(excludedEdges: [10]), Constraints(excludedEdges: [1, 4])] {
        let selected = try selectedEntrance(resolver.resolve(text: "Beta", from: origin, constraints: constraints))
        #expect(selected.endpoint.place == .nodes(starts: [3], goals: [3]))
    }
    for constraints in [Constraints(excludedEdges: [10, 11]), Constraints(minWidthM: 0.9)] {
        #expect(resolver.resolve(text: "Beta", from: origin, constraints: constraints)
                == .unresolved(.noReachableEntrance))
    }
}

@Test func buildingSelectionRejectsUnreachableEntrancesAndMissingOrigin() throws {
    let (resolver, _) = try entranceResolver(entranceGraph(isolated: true))
    #expect(resolver.resolve(text: "Beta", from: Endpoint(node: 1)) == .unresolved(.noReachableEntrance))
    #expect(resolver.resolve(text: "Beta") == .unresolved(.startingPointRequired))
    #expect(resolver.resolve(text: "Beta", from: Endpoint(node: 999)) == .unresolved(.noReachableEntrance))
}

@Test func buildingSelectionUsesMarkedEntrancesNotConnectors() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let resolver = EndpointResolver(graph: graph, search: search)
    let origin = Endpoint(node: try graph.node("GGBL-1640"))
    guard case .resolved(let dow) = resolver.resolve(text: "DOW", from: origin) else { Issue.record("Dow did not resolve"); return }
    let door = try #require(dow.endpoint.entranceEdgeID.flatMap { id in graph.edges.first { $0.edgeID == id } })
    #expect(door.transitionType == .entrance && door.refID?.hasPrefix("DOW-E-") == true)
    #expect(resolver.resolve(buildingID: "missing", from: origin) == .notFound)
}

@Test func unmappedRoomsUseBuildingEntranceWithoutIndoorDirections() throws {
    let (resolver, _) = try entranceResolver(entranceGraph(indoorMapped: false))
    let origin = Endpoint(node: 1)
    for result in [resolver.resolve(roomID: "B-101", from: origin), resolver.resolve(text: "special", from: origin),
                   resolver.resolve(text: "Beta 101", from: origin), resolver.resolve(text: "101 Beta", from: origin),
                   resolver.resolve(text: "Beta 999", from: origin), resolver.resolve(text: "999 Beta", from: origin)] {
        let selected = try selectedEntrance(result)
        #expect(selected.type == .outdoorPoint)
        #expect(selected.noIndoorDirections)
        #expect(selected.endpoint.place == .nodes(starts: [2], goals: [2]))
    }
    let (unreachable, _) = try entranceResolver(entranceGraph(isolated: true, indoorMapped: false))
    #expect(unreachable.resolve(roomID: "B-101", from: origin) == .unresolved(.noReachableEntrance))
}

@Test func entranceTiesAreStableAcrossInputOrdering() throws {
    for reverse in [false, true] {
        let (resolver, _) = try entranceResolver(entranceGraph(equal: true, reverse: reverse))
        for _ in 0..<3 {
            let selected = try selectedEntrance(resolver.resolve(text: "Beta", from: Endpoint(node: 1)))
            #expect(selected.endpoint.place == .nodes(starts: [2], goals: [2]))
        }
    }
}

@Test func selectedEntranceIsFixedAcrossAlternativesAndRerouting() async throws {
    let (resolver, search) = try entranceResolver(entranceGraph())
    let origin = Endpoint(node: 1)
    let selected = try selectedEntrance(resolver.resolve(text: "Beta", from: origin))
    let baseline = try #require(search.baselineRoute(from: origin, to: selected.endpoint, constraints: Constraints()).path)
    #expect(baseline.nodeIDs.last == 2)
    let alternatives = search.alternativeRoutes(from: origin, to: selected.endpoint, constraints: Constraints(),
        baseline: baseline, request: try #require(AlternativeRequest(allIndoor: true, mostlyOutdoor: true,
                                                                    excludeStairs: true, penaltyRounds: 3)))
    #expect(!alternatives.paths.isEmpty)
    #expect(alternatives.paths.allSatisfy { $0.nodeIDs.last == 2 })
    let ranked = await RankedResult.rankRoutes(tripId: "fixed-entrance", search: search, origin: origin,
        destination: selected.endpoint, baseline: baseline, preference: Preference(preset: .balanced))
    let paths = [baseline] + alternatives.paths
    #expect(!ranked.options.isEmpty)
    for option in ranked.options {
        let path = try #require(paths.first { $0.pathID == option.routeId })
        #expect(path.nodeIDs.last == 2)
    }
    let rerouted = try #require(search.reroute(from: Endpoint(node: 3), to: selected.endpoint,
        constraints: Constraints(), pickedLabels: [.mostlyOutdoor]).path)
    #expect(rerouted.nodeIDs.last == 2)
    #expect(search.reroute(from: origin, to: selected.endpoint, constraints: Constraints(excludedEdges: [10]),
                           pickedLabels: []) == .unresolvedEndpoint)
    #expect(search.alternativeRoutes(from: origin, to: selected.endpoint, constraints: Constraints(excludedEdges: [10]),
        baseline: baseline, request: try #require(AlternativeRequest(penaltyRounds: 3))).paths.isEmpty)
    #expect(search.baselineRoute(from: Endpoint(node: 2), to: selected.endpoint, constraints: Constraints()) == .samePlace)
}

@Test func buildingArrivalDoesNotSendIndoorUsersOutside() throws {
    let (resolver, search) = try entranceResolver(entranceGraph())
    #expect(resolver.resolve(text: "Beta", from: Endpoint(node: 4)) == .alreadyThere(buildingID: "B"))
    let selected = try selectedEntrance(resolver.resolve(text: "Beta", from: Endpoint(node: 1)))
    #expect(search.baselineRoute(from: Endpoint(node: 5), to: selected.endpoint, constraints: Constraints()) == .samePlace)
    #expect(search.reroute(from: Endpoint(node: 5), to: selected.endpoint, constraints: Constraints(), pickedLabels: [])
            == .destinationReached)
    // The other door is outside, despite carrying a building floor ID.
    #expect(resolver.resolve(text: "Beta", from: Endpoint(node: 3)) != .alreadyThere(buildingID: "B"))
}

@Test func endpointTypesRemainRoomAndOutdoorOnly() {
    #expect(EndpointType(rawValue: "indoor_room") == .indoorRoom)
    #expect(EndpointType(rawValue: "outdoor_point") == .outdoorPoint)
    #expect(EndpointType(rawValue: "building_entrance") == nil)
    func name(_ type: EndpointType) -> String {
        switch type {
        case .indoorRoom: "indoor_room"
        case .outdoorPoint: "outdoor_point"
        }
    }
    #expect(name(.outdoorPoint) == "outdoor_point")
}

@Test func snappedEntranceSelectionRespectsOneWayApproaches() throws {
    let (resolver, _) = try entranceResolver(entranceGraph(oneWay: true))
    let origin = Endpoint(x: 5, y: 0, maxSnapDistanceM: 1)
    let selected = try selectedEntrance(resolver.resolve(text: "Beta", from: origin))
    #expect(selected.endpoint.place == .nodes(starts: [2], goals: [2]))
    #expect(resolver.resolve(text: "Beta", from: origin, constraints: Constraints(excludedEdges: [10, 4]))
            == .unresolved(.noReachableEntrance))
}

@Test func realPackageBuildingSelectionUsesAnEligibleMarkedEntrance() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let resolver = EndpointResolver(graph: graph, search: search)
    let entrance = try #require(graph.edges.first { $0.transitionType == .entrance && $0.stepFree && !$0.exitOnly })
    let approach = try #require(graph.edges.first {
        $0.kind == .entranceLink && $0.stepFree && ($0.fromNode == entrance.toNode || $0.toNode == entrance.toNode)
    })
    let origin = Endpoint(node: approach.fromNode == entrance.toNode ? approach.toNode : approach.fromNode)
    let selected = try selectedEntrance(resolver.resolve(text: "GGBL", from: origin,
                                                         constraints: Constraints(stepFree: true)))
    let door = try #require(graph.edges.first { $0.edgeID == selected.endpoint.entranceEdgeID })
    #expect(door.transitionType == .entrance)
    #expect(door.stepFree && !door.exitOnly)
    let path = try #require(search.baselineRoute(from: origin, to: selected.endpoint,
                                                constraints: Constraints(stepFree: true)).path)
    #expect(path.nodeIDs.last == door.toNode)
    #expect(selected.type == .outdoorPoint)
}

@Test func unmappedRoomsWithoutMarkedEntrancesRemainUnresolved() throws {
    let base = entranceGraph(indoorMapped: false)
    let nodes = base.nodes.filter { $0.kind != .entrance }
    let ids = Set(nodes.map(\.nodeID))
    let graph = MapGraph(nodes: nodes, edges: base.edges.filter { ids.contains($0.fromNode) && ids.contains($0.toNode) },
        floors: base.floors, landings: [], checksum: base.checksum, directory: base.directory)
    let (resolver, _) = try entranceResolver(graph)
    // CX-A2: with no marked entrance and no pinned door, there is no destination to route to.
    #expect(resolver.resolve(roomID: "B-101", from: Endpoint(node: 1)) == .unresolved(.noDestinationData))
    #expect(resolver.resolve(text: "Beta 999", from: Endpoint(node: 1)) == .unresolved(.noDestinationData))
}

/// CX-A2: the synthetic building without doors, with its main door pinned at junction 6.
private func pinnedGraph() -> MapGraph {
    let base = entranceGraph(indoorMapped: false)
    let nodes = base.nodes.filter { $0.kind != .entrance }
    let ids = Set(nodes.map(\.nodeID))
    let directory = MapDirectory(buildings: [Building(buildingID: "B", name: "Beta", footprint: nil, indoorMapped: false,
                                                      destinationNodeID: 6)],
                                 names: base.directory.names, rooms: base.directory.rooms, aliases: base.directory.aliases)
    return MapGraph(nodes: nodes, edges: base.edges.filter { ids.contains($0.fromNode) && ids.contains($0.toNode) },
                    floors: base.floors, landings: [], checksum: base.checksum, directory: directory)
}

@Test func anUnmappedBuildingWithoutDoorsResolvesToItsPinnedNode() throws {
    let (resolver, search) = try entranceResolver(pinnedGraph())
    let expected = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(node: 6), room: nil, noIndoorDirections: true)
    #expect(resolver.resolve(text: "Beta", from: Endpoint(node: 1)) == .resolved(expected))
    // A room number in an unmapped building arrives at the same door, carrying the room it named.
    guard case .resolved(let room) = resolver.resolve(text: "Beta 101", from: Endpoint(node: 1)) else {
        Issue.record("Beta 101 did not resolve")
        return
    }
    #expect(room.endpoint == Endpoint(node: 6) && room.room?.roomID == "B-101" && room.noIndoorDirections)
    // The pin is never moved by constraints: the route search, not the resolver, applies them.
    #expect(resolver.resolve(buildingID: "B", from: Endpoint(node: 1), constraints: Constraints(stepFree: true)) == .resolved(expected))
    #expect(resolver.resolve(buildingID: "B", from: nil) == .unresolved(.startingPointRequired))
    #expect(resolver.resolve(buildingID: "B", from: Endpoint(node: 6)) == .alreadyThere(buildingID: "B"))
    let path = try #require(search.baselineRoute(from: Endpoint(node: 1), to: expected.endpoint, constraints: Constraints()).path)
    #expect(path.nodeIDs.last == 6)
    #expect(path.instructions(in: pinnedGraph()).last?.text == "Arrive at Beta")
}

@Test func everyRealUnmappedBuildingIsReachableAtItsPin() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let resolver = EndpointResolver(graph: graph, search: search)
    let unmapped = graph.directory.buildings.filter { !$0.indoorMapped }
    #expect(unmapped.count == 17)
    let origin = try #require(graph.directory.rooms.first { $0.roomID == "GGBL-1640" }).nodeID
    for building in unmapped {
        let node = try #require(building.destinationNodeID, "\(building.buildingID) has no pinned door")
        guard case .resolved(let endpoint) = resolver.resolve(text: building.name, from: Endpoint(node: origin)) else {
            Issue.record("\(building.buildingID) did not resolve")
            continue
        }
        #expect(endpoint.endpoint == Endpoint(node: node) && endpoint.type == .outdoorPoint)
        let path = try #require(search.baselineRoute(from: Endpoint(node: origin), to: endpoint.endpoint, constraints: Constraints()).path,
                                "no route to \(building.buildingID)")
        #expect(path.instructions(in: graph).last?.text == "Arrive at \(building.name)")
    }
}

@Test func aFixByAnUnmappedOutlineStillSnapsOutdoors() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let resolver = EndpointResolver(graph: graph, search: search)
    // FXB's pinned door lies on its outline, where a fix would have asked for a room before CX-A2 listed FXB.
    let fxb = try #require(graph.directory.buildings.first { $0.buildingID == "FXB" })
    let door = try #require(graph.nodes.first { $0.nodeID == fxb.destinationNodeID })
    let fix = LocationFix(point: MapPoint(x: door.x, y: door.y), accuracyM: 5, sampledAt: .now)
    guard case .resolved(let start) = resolver.resolve(fix: fix) else {
        Issue.record("a fix at FXB's door did not resolve outdoors: \(resolver.resolve(fix: fix))")
        return
    }
    #expect(start.type == .outdoorPoint)
}
