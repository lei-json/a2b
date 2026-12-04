import Foundation
import MapStore
@testable import RouteFinder
import Testing

private func resolver() throws -> (EndpointResolver, MapGraph) {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    return (EndpointResolver(graph: graph, search: search), graph)
}

private func rooms(_ results: [SearchSuggestion]) -> [Room] {
    results.compactMap { if case .room(let room) = $0 { room } else { nil } }
}

@Test func aPartlyTypedRoomNumberFindsRoomsWhereWholeKeyMatchingFindsNone() throws {
    let (resolver, _) = try resolver()
    #expect(resolver.resolve(text: "211") == .notFound)
    let found = rooms(resolver.suggestions(for: "211"))
    #expect(!found.isEmpty && found.count <= 8)
    #expect(found.allSatisfy { $0.number.hasPrefix("211") })
}

@Test func aCompleteRoomNumberComesBeforeTheLongerOnesItPrefixes() throws {
    let (resolver, _) = try resolver()
    #expect(rooms(resolver.suggestions(for: "2114")).first?.roomID == "DOW-2114")
}

@Test func buildingNamesMatchByPrefixAndCombineWithNumbers() throws {
    let (resolver, _) = try resolver()
    #expect(resolver.suggestions(for: "gg brown").contains { if case .building(let b) = $0 { b.buildingID == "GGBL" } else { false } })
    #expect(rooms(resolver.suggestions(for: "dow 211")).allSatisfy { $0.buildingID == "DOW" && $0.number.hasPrefix("211") })
    #expect(!rooms(resolver.suggestions(for: "dow 211")).isEmpty)
    #expect(resolver.suggestions(for: "   ").isEmpty && resolver.suggestions(for: "zzz").isEmpty)
}

@Test func entrancesAppearOnlyWhenPickingAStartAndShowNoInternalIDs() throws {
    let (resolver, graph) = try resolver()
    func entrances(_ results: [SearchSuggestion]) -> [(String, ResolvedEndpoint)] {
        results.compactMap { if case .entrance(let label, let endpoint) = $0 { (label, endpoint) } else { nil } }
    }
    #expect(entrances(resolver.suggestions(for: "ggbl")).isEmpty)
    let doors = entrances(resolver.suggestions(for: "ggbl", includingEntrances: true, limit: .max))
    #expect(doors.count == 9)
    #expect(doors.allSatisfy { $0.0.hasPrefix("GG Brown Laboratory entrance near room ") && !$0.0.contains("GGBL-") })
    #expect(Set(doors.map(\.0)).count == 9)
    #expect(entrances(resolver.suggestions(for: "entr", includingEntrances: true, limit: .max)).count == 18)
    #expect(entrances(resolver.suggestions(for: "dow", includingEntrances: true)).count == 2)

    let (_, search) = try loadFinder("A2B_PACKAGE")
    let goal = Endpoint(node: try graph.node("DOW-2114"))
    for door in doors where door.1.type == .outdoorPoint {
        if case .path = search.baselineRoute(from: door.1.endpoint, to: goal, constraints: none) { continue }
        Issue.record("no route from \(door.0)")
    }
}

@Test func messagesAreWrittenForStudents() {
    let reasons: [UnresolvedReason] = [.startingPointRequired, .noReachableEntrance, .outlinesUnavailable, .noOutdoorPathNearby,
                                       .invalidCoordinates, .inaccurateFix, .unsupportedCRS, .noSelectableRooms, .roomLocationUnavailable]
    for reason in reasons {
        for jargon in ["zone", "17N", "coordinate", "latitude", "routing", "metres", "marked", "outlines"] {
            #expect(!reason.message.contains(jargon), "\(reason)")
        }
    }
}
