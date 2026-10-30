import MapStore
@testable import RouteFinder
import Testing

@Test func indexHoldsPublicHalfEdgesOnly() throws {
    let (graph, finder) = try loadFinder("A2B_PACKAGE")
    // Counted from the package, so a tracing edit never breaks the test: two halves per public edge, one per exit-only.
    let publicEdges = graph.edges.filter { $0.access == .public }
    #expect(finder.index.halves.count == 2 * publicEdges.count - publicEdges.filter(\.exitOnly).count)
    #expect(finder.index.halves.allSatisfy { finder.index.edges[$0.edge].isPublic })
}

@Test func exitOnlyEdgesHaveNoBackwardHalf() throws {
    let (_, finder) = try loadFinder("A2B_FIXTURE")
    let exitOnly = Set(finder.index.edges.indices.filter { finder.index.edges[$0].exitOnly })
    #expect(exitOnly.count == 2)
    #expect(finder.index.halves.allSatisfy { !exitOnly.contains($0.edge) || $0.forward })
}

@Test func storedLengthIsNeverShorterThanTheStraightLine() throws {
    let (_, finder) = try loadFinder("A2B_PACKAGE")
    let index = finder.index
    #expect(index.edges.allSatisfy { edge in
        edge.lengthMM >= squareRootUp(squaredDistance(index.xMM[edge.from], index.yMM[edge.from],
                                                      index.xMM[edge.to], index.yMM[edge.to]))
    })
}

@Test(arguments: ["spur with length", "transition reversed", "shorter than its chord", "room passed through",
                  "dangling node", "level not a half", "typeless transition"])
func indexRefusesABrokenMap(breakage: String) {
    let graph = outdoorGraph()
    var (nodes, edges) = (graph.nodes, graph.edges)
    switch breakage {
    case "spur with length": edges[1] = edges[1].with(lengthM: 0.5)
    case "transition reversed": edges[3] = edges[3].with(fromNode: 5, toNode: 4)
    case "shorter than its chord": edges[0] = edges[0].with(lengthM: 4)
    case "room passed through": edges.append(edges[0].with(edgeID: 99, fromNode: 3, toNode: 1))
    case "level not a half":
        nodes[0] = Node(nodeID: 1, kind: .attach, floorID: "A-1", level: 1.3, x: 0, y: 0, refID: nil)
    case "typeless transition": edges[3] = edges[3].with(transitionType: .some(nil))
    default: edges[0] = edges[0].with(toNode: 1000)
    }
    #expect(throws: RouteIndexError.self) {
        try RouteSearch.build(MapGraph(nodes: nodes, edges: edges, floors: graph.floors, landings: graph.landings,
                                       checksum: graph.checksum)).get()
    }
}

@Test func outdoorFixtureBuilds() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    #expect(Set(finder.index.component).count == 1)
}
