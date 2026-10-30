import MapStore
@testable import RouteFinder
import Testing

@Test func indexHoldsPublicHalfEdgesOnly() throws {
    let (graph, finder) = try loadFinder("A2B_PACKAGE")
    #expect(graph.edges.filter { $0.access == .public }.count == 433)
    #expect(finder.index.halves.count == 866)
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
                  "dangling node"])
func indexRefusesABrokenMap(breakage: String) {
    var graph = outdoorGraph()
    switch breakage {
    case "spur with length": graph.edges[1].lengthM = 0.5
    case "transition reversed": (graph.edges[3].fromNode, graph.edges[3].toNode) = (5, 4)
    case "shorter than its chord": graph.edges[0].lengthM = 4
    case "room passed through":
        graph.edges.append(Edge(edgeID: 99, fromNode: 3, toNode: 1, kind: .corridor, lengthM: 5, shape: ""))
    default: graph.edges[0].toNode = 1000
    }
    #expect(throws: RouteIndexError.self) { try RouteFinder.build(graph).get() }
}

@Test func outdoorFixtureBuilds() throws {
    let finder = try RouteFinder.build(outdoorGraph()).get()
    #expect(Set(finder.index.part).count == 1)
}
