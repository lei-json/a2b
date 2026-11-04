import Foundation
import Testing
@testable import RouteFinder

@Suite("RANK-3, 4, 6 Route Ranking Engine Tests")
struct RouteRankingEngineTests {

    let baseline = RouteCandidate(
        id: "BASE",
        timeSeconds: 300.0,
        outdoorTimeSeconds: 120.0,
        floorChanges: 2,
        stairFloors: 2,
        isBaseline: true
    )

    let indoorAlt = RouteCandidate(
        id: "ALT_INDOOR",
        timeSeconds: 330.0,
        outdoorTimeSeconds: 0.0,
        floorChanges: 2,
        stairFloors: 2
    )

    let outdoorAlt = RouteCandidate(
        id: "ALT_OUTDOOR",
        timeSeconds: 270.0,
        outdoorTimeSeconds: 250.0,
        floorChanges: 0,
        stairFloors: 0
    )

    // MARK: - Triggers & Baseline-Only

    @Test("Pure Fastest preference returns baseline-only even in bad weather")
    func testFastestBlocksWeatherTrigger() {
        let pref = Preference(preset: .fastest)
        let badWeather = WeatherContext(status: .fresh, discomfort: 0.9)

        let result = RouteRankingEngine.rankSync(
            tripId: "T1",
            baseline: baseline,
            alternatives: [indoorAlt, outdoorAlt],
            preference: pref,
            weather: badWeather
        )

        #expect(result.status == .baselineOnly)
        #expect(result.trigger == .none)
        #expect(result.options.count == 1)
        #expect(result.options[0].routeId == "BASE")
        #expect(result.options[0].isBaseline == true)
    }

    @Test("No preference and pleasant weather returns baseline-only")
    func testNoPreferenceNoWeatherTrigger() {
        let goodWeather = WeatherContext(status: .fresh, discomfort: 0.2)

        let result = RouteRankingEngine.rankSync(
            tripId: "T1",
            baseline: baseline,
            alternatives: [indoorAlt, outdoorAlt],
            preference: nil,
            weather: goodWeather
        )

        #expect(result.status == .baselineOnly)
        #expect(result.trigger == .none)
        #expect(result.options.count == 1)
    }

    @Test("Bad weather triggers ranking with Balanced weights when no preference set")
    func testBadWeatherTriggersBalancedRanking() {
        let badWeather = WeatherContext(status: .fresh, discomfort: 0.8)

        let result = RouteRankingEngine.rankSync(
            tripId: "T1",
            baseline: baseline,
            alternatives: [indoorAlt, outdoorAlt],
            preference: nil,
            weather: badWeather
        )

        #expect(result.status == .ranked)
        #expect(result.trigger == .weather)
        #expect(result.preferenceUsed?.preset == .balanced)
        #expect(result.options.count > 1)
    }

    // MARK: - Candidate Filtering (Alternatives Only)

    @Test("Stay Indoors filters out outdoor alternatives while preserving baseline")
    func testStayIndoorsFiltersAlternativesOnly() {
        let pref = Preference(preset: .stayIndoors)

        let result = RouteRankingEngine.rankSync(
            tripId: "T1",
            baseline: baseline, // baseline has 120s outdoor time
            alternatives: [indoorAlt, outdoorAlt], // outdoorAlt has 250s outdoor
            preference: pref
        )

        #expect(result.status == .ranked)
        let ids = result.options.map(\.routeId)
        #expect(!ids.contains("ALT_OUTDOOR"))
        #expect(ids.contains("ALT_INDOOR"))
        #expect(ids.contains("BASE"))
    }

    @Test("Max extra minutes filters out slow alternatives while preserving baseline")
    func testMaxExtraMinutesFilter() {
        let pref = Preference(preset: .balanced, maxExtraMinutes: 1) // max 60s extra

        let verySlowAlt = RouteCandidate(
            id: "ALT_SLOW",
            timeSeconds: 400.0, // baseline is 300s, minTime is 270s; 400 > 270 + 60
            outdoorTimeSeconds: 0.0,
            floorChanges: 1
        )

        let result = RouteRankingEngine.rankSync(
            tripId: "T1",
            baseline: baseline,
            alternatives: [outdoorAlt, verySlowAlt],
            preference: pref
        )

        let ids = result.options.map(\.routeId)
        #expect(!ids.contains("ALT_SLOW"))
        #expect(ids.contains("BASE"))
    }

    // MARK: - Pareto Dominance & Pruning

    @Test("Clearly inferior alternatives are pruned but baseline is immune")
    func testParetoDominancePruning() {
        let pref = Preference(preset: .balanced)

        let dominatedAlt = RouteCandidate(
            id: "ALT_DOMINATED",
            timeSeconds: 290.0,
            outdoorTimeSeconds: 260.0,
            floorChanges: 1
        )

        let result = RouteRankingEngine.rankSync(
            tripId: "T1",
            baseline: baseline,
            alternatives: [outdoorAlt, dominatedAlt],
            preference: pref
        )

        let ids = result.options.map(\.routeId)
        #expect(!ids.contains("ALT_DOMINATED"))
        #expect(ids.contains("ALT_OUTDOOR"))
        #expect(ids.contains("BASE"))
    }

    // MARK: - Top 3 & Guaranteed Baseline Presence

    @Test("At most 3 options returned and baseline is always included")
    func testTop3WithGuaranteedBaseline() {
        let pref = Preference(preset: .balanced)

        // Trade-offs: each route improves outdoor time as time increases
        let alt1 = RouteCandidate(id: "A1", timeSeconds: 100.0, outdoorTimeSeconds: 80.0, floorChanges: 2)
        let alt2 = RouteCandidate(id: "A2", timeSeconds: 110.0, outdoorTimeSeconds: 60.0, floorChanges: 2)
        let alt3 = RouteCandidate(id: "A3", timeSeconds: 120.0, outdoorTimeSeconds: 40.0, floorChanges: 2)
        let alt4 = RouteCandidate(id: "A4", timeSeconds: 130.0, outdoorTimeSeconds: 20.0, floorChanges: 2)

        let result = RouteRankingEngine.rankSync(
            tripId: "T1",
            baseline: baseline, // baseline has time 300s, outdoor 120s and will rank 5th
            alternatives: [alt1, alt2, alt3, alt4],
            preference: pref
        )

        #expect(result.status == .ranked)
        #expect(result.options.count == 3)
        let ids = result.options.map(\.routeId)
        #expect(ids.contains("BASE"))
        // First two by score are A4 (score 190) and A3 (score 200)
        #expect(ids.contains("A4"))
        #expect(ids.contains("A3"))
    }

    // MARK: - Async Budget & Timeout Fallback (RANK-6)

    @Test("Async rank completes within budget under normal conditions")
    func testAsyncRankSuccess() async {
        let pref = Preference(preset: .balanced)
        let result = await RouteRankingEngine.rank(
            tripId: "T1",
            baseline: baseline,
            alternatives: [indoorAlt, outdoorAlt],
            preference: pref
        )

        #expect(result.status == .ranked)
        #expect(result.options.count >= 2)
    }

    @Test("Async rank falls back to baseline-only when timeout fires")
    func testAsyncRankTimeoutFallback() async {
        let pref = Preference(preset: .balanced)

        let result = await RouteRankingEngine.rank(
            tripId: "T1",
            baseline: baseline,
            alternatives: [indoorAlt, outdoorAlt],
            preference: pref,
            timeoutSeconds: 0.005,
            operationDelayNanoseconds: 50_000_000
        )

        #expect(result.status == .baselineOnly)
        #expect(result.fallbackReason == "timeout_exceeded")
        #expect(result.options.count == 1)
        #expect(result.options[0].routeId == "BASE")
    }

    // MARK: - Fault Tolerance & Defensive Handling

    @Test("Corrupted baseline candidate falls back to baseline-only")
    func testInvalidBaselineFallback() {
        let invalidBaseline = RouteCandidate(id: "BAD", timeSeconds: -50.0, outdoorTimeSeconds: 10.0, isBaseline: true)
        let pref = Preference(preset: .balanced)

        let result = RouteRankingEngine.rankSync(
            tripId: "T1",
            baseline: invalidBaseline,
            alternatives: [indoorAlt],
            preference: pref
        )

        #expect(result.status == .baselineOnly)
        #expect(result.fallbackReason == "invalid_baseline")
        #expect(result.options.count == 1)
        #expect(result.options[0].routeId == "BAD")
    }

    @Test("Corrupted alternative candidate is discarded without breaking ranking")
    func testInvalidAlternativeFilteredOut() {
        let badAlt = RouteCandidate(id: "BAD_ALT", timeSeconds: Double.nan, outdoorTimeSeconds: 10.0)
        let pref = Preference(preset: .balanced)

        let result = RouteRankingEngine.rankSync(
            tripId: "T1",
            baseline: baseline,
            alternatives: [badAlt, indoorAlt],
            preference: pref
        )

        #expect(result.status == .ranked)
        let ids = result.options.map(\.routeId)
        #expect(!ids.contains("BAD_ALT"))
        #expect(ids.contains("BASE"))
        #expect(ids.contains(indoorAlt.id))
    }

    @Test("Pareto-dominated alternative is pruned from returned options")
    func testParetoDominatedAlternativePruned() {
        let pref = Preference(preset: .balanced)
        // Alt A: 250s, 30s outdoor, 1 floor
        let altA = RouteCandidate(id: "ALT_A", timeSeconds: 250.0, outdoorTimeSeconds: 30.0, floorChanges: 1)
        // Alt B: 260s, 40s outdoor, 2 floors (strictly beaten by Alt A on all 3 metrics)
        let altB = RouteCandidate(id: "ALT_B", timeSeconds: 260.0, outdoorTimeSeconds: 40.0, floorChanges: 2)

        let result = RouteRankingEngine.rankSync(
            tripId: "T1",
            baseline: baseline,
            alternatives: [altA, altB],
            preference: pref
        )

        let ids = result.options.map(\.routeId)
        #expect(ids.contains("ALT_A"))
        #expect(!ids.contains("ALT_B"))
    }
}
