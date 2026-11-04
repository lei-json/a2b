import MapStore
@testable import RouteFinder
import Testing

@Test(arguments: [
    // kind, transition type, length mm, climb walking forward, forward ms, backward ms
    (Edge.Kind.corridor, Edge.TransitionType?.none, 13000, 0, 10000, 10000),
    (.lobby, nil, 1, 0, 1, 1),
    (.connector, nil, 500, 0, 385, 385),
    (.ramp, nil, 2600, 0, 2000, 2000),
    (.outdoor, nil, 14000, 0, 10000, 10000),
    (.entranceLink, nil, 2000, 0, 1429, 1429),
    (.spur, nil, 0, 0, 0, 0),
    (.transition, .connector, 0, 0, 2500, 2500),
    (.transition, .entrance, 0, 0, 10000, 10000),
    (.transition, .stair, 0, 0, 5000, 0),
    (.transition, .elevator, 0, 0, 40000, 0),
    (.transition, .ramp, 0, 0, 0, 0),
    (.stair, nil, 3000, 2, 17308, 13308),
    (.stair, nil, 0, 1, 7500, 5500),
    (.elevator, nil, 0, 8, 20000, 20000),
    (.elevator, nil, 1300, 1, 3500, 3500),
])
func costTableRow(kind: Edge.Kind, type: Edge.TransitionType?, lengthMM: Int, climb: Int, forward: Int, backward: Int) {
    #expect(standardCost(kind, type, lengthMM: lengthMM, forward: true, climb: climb) == forward)
    #expect(standardCost(kind, type, lengthMM: lengthMM, forward: false, climb: -climb) == backward)
}

@Test func pinnedRoundingRule() {
    #expect(decimetres(0.25) == 3)              // Python's round() would give 2
    #expect(millimetres(277350.125) == 277350125)
    #expect(squareRoot(8) == 2 && squareRootUp(8) == 3 && squareRootUp(9) == 3)
    #expect(walkingMS(1, mmPerS: indoorMMPerS) == 1)
    #expect(estimateMS(1399) == 999)
}

@Test func profileArithmetic() throws {
    let edge = EdgeFacts(edgeID: 1, from: 0, to: 1, kind: .corridor, transitionType: nil, lengthMM: 1301, stepFree: true,
                         minClearWidthM: nil, covered: true, building: "DOW", isPublic: true, exitOnly: false, shape: [])
    let half = Half(from: 0, to: 1, edge: 0, part: 0, forward: true, lengthMM: 1301, cost: 1001)
    #expect(CostProfile.standard.cost(half, edge) == 1001)
    #expect(CostProfile(label: .penalty(1), penalty: [1500]).cost(half, edge) == 1502)
    // One round-up of the whole product, not one per factor.
    let both = CostProfile(label: .penalty(2), penalty: [2250], endpointBuildings: ["GGBL"])
    #expect(both.cost(half, edge) == 9009)
    #expect(CostProfile(label: .mostlyOutdoor, endpointBuildings: ["DOW"]).cost(half, edge) == 1001)

    let crossing = EdgeFacts(edgeID: 2, from: 0, to: 1, kind: .transition, transitionType: .connector, lengthMM: 0,
                             stepFree: true, minClearWidthM: nil, covered: true, building: nil, isPublic: true,
                             exitOnly: false, shape: [])
    let door = Half(from: 0, to: 1, edge: 0, part: 0, forward: true, lengthMM: 0, cost: 2500)
    #expect(CostProfile(label: .mostlyOutdoor, endpointBuildings: [], surcharge: [.connector: 60000]).cost(door, crossing)
        == 62500)
}

@Test func profileRefusesExcludingSpursOrTransitions() async {
    await #expect(processExitsWith: .failure) { _ = CostProfile(label: .allIndoor, excludedKinds: [.spur]) }
    await #expect(processExitsWith: .failure) { _ = CostProfile(label: .allIndoor, excludedKinds: [.transition]) }
}

@Test func searchLabelsUseTheProposalNames() {
    #expect([SearchLabel.standard, .allIndoor, .mostlyOutdoor, .excludeStairs, .penalty(2)].map(\.description)
        == ["standard", "all-indoor", "mostly-outdoor", "exclude-stairs", "penalty-2"])
}

@Test func alternativeRequestRefusesOtherRoundCounts() {
    #expect(AlternativeRequest(penaltyRounds: 4) == nil)
    #expect(AlternativeRequest(penaltyRounds: -1) == nil)
    #expect(AlternativeRequest(penaltyRounds: 3) != nil)
}
