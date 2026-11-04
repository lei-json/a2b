import MapStore
@testable import RouteFinder
import Testing

let none = Constraints()

@Test(arguments: [("DOW-101", "DOW-201", 50770, Edge.Kind.stair), ("DOW-101", "DOW-501", 98462, .elevator),
                  ("DOW-301", "DOW-302", 23079, .corridor), ("DOW-201", "GGBL-2201", 51156, .connector)])
func handWorkedFixtureCost(from: String, to: String, cost: Int, uses kind: Edge.Kind) throws {
    let (graph, finder) = try loadFinder("A2B_FIXTURE")
    let path = try #require(finder.baselineRoute(from: Endpoint(node: try graph.node(from)), to: Endpoint(node: try graph.node(to)),
                                                 constraints: none).path)
    #expect(path.costMS == cost)
    #expect(try path.halfEdges.contains { try graph.edge($0.edgeID).kind == kind })
}

@Test func twoRoomsOnOneAttachNode() throws {
    let (graph, finder) = try loadFinder("A2B_PACKAGE")
    let path = try #require(finder.baselineRoute(from: Endpoint(node: try graph.node("GGBL-1640")),
                                                 to: Endpoint(node: try graph.node("GGBL-1644")), constraints: none).path)
    #expect(path.costMS == 0)
    let spurs = try path.halfEdges.map { try graph.edge($0.edgeID) }
    #expect(spurs.map(\.kind) == [.spur, .spur])
    // Spurs run attach -> room, so both rooms hang on the node the path passes through; no hard-coded id to go stale.
    #expect(Set(spurs.map(\.fromNode)) == [path.nodeIDs[1]])
}

@Test func suiteMemberToItsParent() throws {
    let (graph, finder) = try loadFinder("A2B_PACKAGE")
    let parent = Endpoint(node: try graph.node("DOW-2029"))
    #expect(finder.baselineRoute(from: parent, to: parent, constraints: none) == .samePlace)
}

@Test func unresolvedEndpoints() throws {
    let (graph, finder) = try loadFinder("A2B_PACKAGE")
    let room = Endpoint(node: try graph.node("GGBL-1640"))
    #expect(finder.baselineRoute(from: room, to: finder.buildingEndpoint("EECS"), constraints: none) == .unresolvedEndpoint)
    #expect(finder.baselineRoute(from: room, to: Endpoint(node: 999_999), constraints: none) == .unresolvedEndpoint)
    // Dow has no traced entrance, but its connector to GGBL gives it a goal.
    #expect(finder.baselineRoute(from: room, to: finder.buildingEndpoint("DOW"), constraints: none).path != nil)
}

@Test func connectedBuildingsMeetAtTheDoorway() throws {
    let (graph, finder) = try loadFinder("A2B_PACKAGE")
    let path = try #require(finder.baselineRoute(from: finder.buildingEndpoint("DOW"), to: finder.buildingEndpoint("GGBL"),
                                                 constraints: none).path)
    #expect(try path.halfEdges.map { try graph.edge($0.edgeID).kind } == [.connector])
}

@Test func originInsideTheDestinationBuilding() throws {
    let (graph, finder) = try loadFinder("A2B_FIXTURE")
    #expect(finder.baselineRoute(from: Endpoint(node: try graph.node("DOW-101")), to: finder.buildingEndpoint("DOW"),
                                 constraints: none) == .samePlace)
}

@Test func buildingDestinationNeverEndsAtAnExitOnlyEntrance() throws {
    let graph = outdoorGraph()
    let finder = try RouteSearch.build(graph).get()
    let building = finder.buildingEndpoint("B")
    #expect(building.place == .nodes(starts: [8, 13, 18], goals: [8, 13]))
    let path = try #require(finder.baselineRoute(from: Endpoint(x: 40, y: -9), to: building, constraints: none).path)
    #expect(path.nodeIDs.first == 22)
    #expect(path.nodeIDs.last == 13)
}

/// The step-off exception is for landings only: a building origin starts at its doors, and a door the user reported
/// blocked must stay blocked.
@Test func excludedDoorStaysExcludedFromABuildingOrigin() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let path = try #require(finder.baselineRoute(from: finder.buildingEndpoint("B"), to: Endpoint(node: 15),
                                                 constraints: Constraints(excludedEdges: [12])).path)
    #expect(!path.halfEdges.contains { $0.edgeID == 12 })
    #expect(path.nodeIDs.first == 8)
}

@Test(arguments: [("DOW-STAIR-1", "DOW-301", Edge.Kind.stair), ("DOW-ELEV-1", "DOW-501", .elevator)])
func startOnAnExcludedLanding(link: String, to: String, excluded kind: Edge.Kind) throws {
    let (graph, finder) = try loadFinder("A2B_FIXTURE")
    let landing = try #require(graph.nodes.first { $0.refID == link && $0.kind == .vertical && $0.floorID == "DOW-3" }).nodeID
    let path = try #require(finder.baselineRoute(from: Endpoint(node: landing), to: Endpoint(node: try graph.node(to)),
                                                 constraints: Constraints(excludedVerticalLinks: [link])).path)
    #expect(try graph.edge(path.halfEdges[0].edgeID).kind == .transition && !path.halfEdges[0].forward)
    #expect(try !path.halfEdges.contains { try graph.edge($0.edgeID).kind == kind })
}

@Test func startAndGoalOnOneSplitEdge() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let path = try #require(finder.baselineRoute(from: Endpoint(x: 14, y: 1), to: Endpoint(x: 18, y: 1), constraints: none).path)
    #expect(path.halfEdges == [RoutePath.HalfEdge(edgeID: 18, part: 2, forward: true)])
    #expect(path.nodeIDs == [-1, -2])
    #expect(path.costMS == 2858)
    #expect(finder.baselineRoute(from: Endpoint(x: 14, y: 1), to: Endpoint(x: 14.005, y: 2), constraints: none) == .samePlace)
}

@Test func snapWithinACentimetreUsesTheNode() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let path = try #require(finder.baselineRoute(from: Endpoint(x: 20.004, y: 0.3), to: Endpoint(node: 3), constraints: none).path)
    #expect(path.nodeIDs.first == 20)
}

@Test func snapRespectsStepFree() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let origin = Endpoint(x: 19.6, y: -2), destination = Endpoint(node: 15)
    let stepped = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    #expect(stepped.halfEdges.first?.edgeID == 23)
    let path = try #require(finder.baselineRoute(from: origin, to: destination, constraints: Constraints(stepFree: true)).path)
    #expect(path.halfEdges.first == RoutePath.HalfEdge(edgeID: 18, part: 2, forward: true))
    #expect(!path.halfEdges.contains { $0.edgeID == 18 && $0.part == 0 })
}

@Test func privateRoomCutOffFromPublicSpace() throws {
    for (variable, from, to) in [("A2B_PACKAGE", "GGBL-1640", "GGBL-1171"), ("A2B_FIXTURE", "DOW-501", "DOW-505")] {
        let (graph, finder) = try loadFinder(variable)
        #expect(finder.baselineRoute(from: Endpoint(node: try graph.node(from)),
                                     to: Endpoint(node: try graph.node(to), isPrivateRoom: true),
                                     constraints: none) == .privateAccessOnly)
    }
}

@Test func failuresNameWhatToRelax() throws {
    let (graph, finder) = try loadFinder("A2B_FIXTURE")
    let origin = Endpoint(node: try graph.node("DOW-201"))
    let both = Endpoint(node: try graph.node("GGBL-2301")), either = Endpoint(node: try graph.node("GGBL-2201"))
    let doorway = try #require(graph.edges.first { $0.minClearWidthM != nil && !$0.stepFree }).edgeID
    let wheelchair = Constraints(stepFree: true, minWidthM: 0.9)
    #expect(finder.baselineRoute(from: origin, to: both, constraints: wheelchair) == .noRouteUnderConstraints([.both]))
    #expect(finder.baselineRoute(from: origin, to: either, constraints: wheelchair)
        == .noRouteUnderConstraints([.stepFree, .minWidth]))
    #expect(finder.baselineRoute(from: origin, to: both, constraints: Constraints(stepFree: true))
        == .noRouteUnderConstraints([.stepFree]))
    #expect(finder.baselineRoute(from: origin, to: both, constraints: Constraints(excludedEdges: [doorway]))
        == .blockedByExclusions)
    #expect(finder.baselineRoute(from: origin, to: both, constraints: Constraints(stepFree: true, excludedEdges: [doorway]))
        == .blockedByExclusions)
    #expect(finder.baselineRoute(from: Endpoint(node: try graph.node("GGBL-E-EXIT", .entrance)), to: origin, constraints: none)
        == .noRoute)
}

@Test func parallelHallwaysAndARepeatingPenaltyRound() throws {
    let (graph, finder) = try loadFinder("A2B_FIXTURE")
    let origin = Endpoint(node: try graph.node("DOW-301")), destination = Endpoint(node: try graph.node("DOW-302"))
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    let alternatives = finder.alternativeRoutes(from: origin, to: destination, constraints: none, baseline: baseline,
                                                request: try #require(AlternativeRequest(penaltyRounds: 3)))
    #expect(alternatives.paths.map(\.labels) == [[.penalty(1)]])
    #expect(alternatives.paths[0].pathID != baseline.pathID)
    #expect(alternatives.paths[0].nodeIDs.first == baseline.nodeIDs.first)
    #expect(alternatives.paths[0].costMS == 24895)
    // Round 2 finds the baseline again, so round 3 never runs.
    #expect(alternatives.baselineLabels == [.penalty(2)])
}

@Test func targetedAlternatives() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let origin = Endpoint(node: 3), destination = Endpoint(node: 15)
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    #expect(baseline.costMS == 35772)
    let alternatives = finder.alternativeRoutes(from: origin, to: destination, constraints: none, baseline: baseline,
                                                request: try #require(AlternativeRequest(allIndoor: true, mostlyOutdoor: true)))
    #expect(alternatives.baselineLabels == [.allIndoor])
    #expect(alternatives.paths.map(\.labels) == [[.mostlyOutdoor]])
    #expect(alternatives.paths[0].costMS == 41982)
    #expect(alternatives.paths[0].halfEdges.contains { $0.edgeID == 18 })

    let fromOutside = finder.alternativeRoutes(from: Endpoint(x: 16, y: 1), to: destination, constraints: none,
                                               baseline: baseline, request: try #require(AlternativeRequest(allIndoor: true)))
    #expect(fromOutside.paths.count == 1)
    #expect(fromOutside.paths[0].labels == [.allIndoor])
    #expect(fromOutside.paths[0].metrics.outdoorTimeMS == 0)
}

@Test func rerouteFallsBackToStandardOutdoors() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let path = try #require(finder.reroute(from: Endpoint(x: 16, y: 1), to: Endpoint(node: 15), constraints: none,
                                           pickedLabels: [.allIndoor]).path)
    #expect(path.labels == [.standard])
    let indoors = try #require(finder.reroute(from: Endpoint(node: 3), to: Endpoint(node: 15), constraints: none,
                                              pickedLabels: [.standard, .allIndoor]).path)
    #expect(indoors.labels == [.allIndoor])
}

@Test func rerouteAtTheDestinationRoom() throws {
    let (graph, finder) = try loadFinder("A2B_FIXTURE")
    let room = try graph.node("DOW-101")
    let attach = try #require(graph.edges.first { $0.toNode == room }).fromNode
    for origin in [attach, room] {
        #expect(finder.reroute(from: Endpoint(node: origin), to: Endpoint(node: room), constraints: none, pickedLabels: [])
            == .destinationReached)
    }
}

@Test func arrivalCheckStaysOnTheOriginFloor() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    // Up a 3 m ramp to the mezzanine, and across the 0.5 m doorway into B: both within 5 m, neither on the floor.
    for (origin, room) in [(1, 28), (6, 11)] {
        #expect(finder.reroute(from: Endpoint(node: origin), to: Endpoint(node: room), constraints: none,
                               pickedLabels: []).path != nil)
    }
}
