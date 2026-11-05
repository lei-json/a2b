import Foundation
import Testing
@testable import RouteFinder

@Suite("RANK-3 & RANK-4 Route Scorer Tests")
struct RouteScorerTests {

    // MARK: - Scoring Formula Tests (RANK-3)

    @Test("With Fastest preset, score order equals time order")
    func testFastestScoreEqualsTime() {
        let pref = Preference(preset: .fastest)
        let weights = WeightCalculator.compute(preference: pref)

        let r1 = RouteCandidate(id: "R1", timeSeconds: 150.0, outdoorTimeSeconds: 60.0, floorChanges: 2, stairFloors: 2)
        let r2 = RouteCandidate(id: "R2", timeSeconds: 120.0, outdoorTimeSeconds: 100.0, floorChanges: 4, stairFloors: 4)
        let r3 = RouteCandidate(id: "R3", timeSeconds: 200.0, outdoorTimeSeconds: 0.0, floorChanges: 0, stairFloors: 0)

        let weather = WeatherContext(status: .fresh, discomfort: 0.9)

        let s1 = RouteScorer.calculateScore(candidate: r1, weights: weights, weather: weather)
        let s2 = RouteScorer.calculateScore(candidate: r2, weights: weights, weather: weather)
        let s3 = RouteScorer.calculateScore(candidate: r3, weights: weights, weather: weather)

        #expect(s1 == 150.0)
        #expect(s2 == 120.0)
        #expect(s3 == 200.0)
        #expect(s2 < s1 && s1 < s3)
    }

    @Test("Balanced scoring formula without weather")
    func testBalancedScoringNoWeather() {
        let pref = Preference(preset: .balanced)
        let weights = WeightCalculator.compute(preference: pref)

        let candidate = RouteCandidate(
            id: "R1",
            timeSeconds: 300.0,
            outdoorTimeSeconds: 60.0,
            floorChanges: 2,
            stairFloors: 2
        )

        // Expected: 300 + (60 * 1.0 * (1 + 0)) + (2 * 20) + (2 * 5) = 410.0
        let score = RouteScorer.calculateScore(candidate: candidate, weights: weights, weather: nil)
        #expect(score == 410.0)
    }

    @Test("Scoring formula with weather discomfort")
    func testScoringWithWeatherDiscomfort() {
        let pref = Preference(preset: .balanced)
        let weights = WeightCalculator.compute(preference: pref)

        let weather = WeatherContext(status: .fresh, discomfort: 0.8)

        let candidate = RouteCandidate(
            id: "R1",
            timeSeconds: 200.0,
            outdoorTimeSeconds: 50.0,
            floorChanges: 1,
            stairFloors: 1
        )

        // Outdoor: 50 * 1.0 * (1 + 2 * 0.8) = 130.0
        // Total: 200 + 130 + 20 + 5 = 355.0
        let score = RouteScorer.calculateScore(candidate: candidate, weights: weights, weather: weather)
        #expect(abs(score - 355.0) < 0.001)
    }

    @Test("Weather unavailable forces discomfort to 0")
    func testWeatherUnavailableDiscomfortZero() {
        let pref = Preference(preset: .stayIndoors)
        let weights = WeightCalculator.compute(preference: pref)

        let weather = WeatherContext(status: .unavailable, discomfort: 0.7)
        #expect(weather.discomfort == 0.0)

        let candidate = RouteCandidate(
            id: "R1",
            timeSeconds: 100.0,
            outdoorTimeSeconds: 20.0,
            floorChanges: 1,
            stairFloors: 0
        )

        // Outdoor: 20 * 4.0 * (1 + 0) = 80.0
        // Total: 100 + 80 + 20 = 200.0
        let score = RouteScorer.calculateScore(candidate: candidate, weights: weights, weather: weather)
        #expect(score == 200.0)
    }

    @Test("Stale weather forces discomfort to 0")
    func testWeatherStaleDiscomfortZero() {
        let pref = Preference(preset: .balanced)
        let weights = WeightCalculator.compute(preference: pref)

        let weather = WeatherContext(status: .stale, discomfort: 0.9)
        let candidate = RouteCandidate(id: "R1", timeSeconds: 100.0, outdoorTimeSeconds: 20.0, floorChanges: 0, stairFloors: 0)

        // Outdoor: 20 * 1.0 * (1 + 0) = 20.0 -> Total: 120.0
        let score = RouteScorer.calculateScore(candidate: candidate, weights: weights, weather: weather)
        #expect(score == 120.0)
    }

    @Test("Corrupted candidate returns infinity")
    func testCorruptedCandidateReturnsInfinity() {
        let pref = Preference(preset: .balanced)
        let weights = WeightCalculator.compute(preference: pref)

        let badCandidate = RouteCandidate(id: "BAD", timeSeconds: Double.nan, outdoorTimeSeconds: 10.0)
        #expect(!badCandidate.isValid)
        #expect(RouteScorer.calculateScore(candidate: badCandidate, weights: weights) == Double.infinity)
    }

    @Test("Bus candidate includes bus penalty when present")
    func testBusPenaltyScoring() {
        let pref = Preference(preset: .avoidBus)
        let weightsWithTransit = WeightCalculator.compute(preference: pref, transitEnabled: true)
        let weightsNoTransit = WeightCalculator.compute(preference: pref, transitEnabled: false)

        let busCandidate = RouteCandidate(
            id: "BUS1",
            timeSeconds: 200.0,
            outdoorTimeSeconds: 30.0,
            floorChanges: 0,
            stairFloors: 0,
            isBus: true
        )

        let scoreWithTransit = RouteScorer.calculateScore(candidate: busCandidate, weights: weightsWithTransit)
        #expect(scoreWithTransit == 530.0)

        let scoreNoTransit = RouteScorer.calculateScore(candidate: busCandidate, weights: weightsNoTransit)
        #expect(scoreNoTransit == 230.0)
    }

    // MARK: - Pareto Dominance Tests (RANK-4)

    @Test("Candidate beaten on time alone is clearly inferior")
    func testParetoDominanceTimeBeaten() {
        let better = RouteCandidate(id: "A", timeSeconds: 100.0, outdoorTimeSeconds: 50.0, floorChanges: 2)
        let worse = RouteCandidate(id: "B", timeSeconds: 120.0, outdoorTimeSeconds: 50.0, floorChanges: 2)

        #expect(RouteScorer.isClearlyInferior(candidate: worse, comparedTo: better))
        #expect(!RouteScorer.isClearlyInferior(candidate: better, comparedTo: worse))
    }

    @Test("Candidate beaten on outdoor time alone is clearly inferior")
    func testParetoDominanceOutdoorBeaten() {
        let better = RouteCandidate(id: "A", timeSeconds: 100.0, outdoorTimeSeconds: 20.0, floorChanges: 2)
        let worse = RouteCandidate(id: "B", timeSeconds: 100.0, outdoorTimeSeconds: 50.0, floorChanges: 2)

        #expect(RouteScorer.isClearlyInferior(candidate: worse, comparedTo: better))
        #expect(!RouteScorer.isClearlyInferior(candidate: better, comparedTo: worse))
    }

    @Test("Candidate beaten on floor changes alone is clearly inferior")
    func testParetoDominanceFloorsBeaten() {
        let better = RouteCandidate(id: "A", timeSeconds: 100.0, outdoorTimeSeconds: 50.0, floorChanges: 1)
        let worse = RouteCandidate(id: "B", timeSeconds: 100.0, outdoorTimeSeconds: 50.0, floorChanges: 3)

        #expect(RouteScorer.isClearlyInferior(candidate: worse, comparedTo: better))
        #expect(!RouteScorer.isClearlyInferior(candidate: better, comparedTo: worse))
    }

    @Test("Candidate with trade-off is NOT inferior")
    func testParetoDominanceTradeoffNotInferior() {
        let fastOutdoor = RouteCandidate(id: "A", timeSeconds: 100.0, outdoorTimeSeconds: 80.0, floorChanges: 1)
        let slowIndoor = RouteCandidate(id: "B", timeSeconds: 140.0, outdoorTimeSeconds: 0.0, floorChanges: 1)

        #expect(!RouteScorer.isClearlyInferior(candidate: fastOutdoor, comparedTo: slowIndoor))
        #expect(!RouteScorer.isClearlyInferior(candidate: slowIndoor, comparedTo: fastOutdoor))
    }

    @Test("Identical candidates are not inferior to each other")
    func testParetoDominanceIdentical() {
        let a = RouteCandidate(id: "A", timeSeconds: 100.0, outdoorTimeSeconds: 50.0, floorChanges: 2)
        let b = RouteCandidate(id: "B", timeSeconds: 100.0, outdoorTimeSeconds: 50.0, floorChanges: 2)

        #expect(!RouteScorer.isClearlyInferior(candidate: a, comparedTo: b))
        #expect(!RouteScorer.isClearlyInferior(candidate: b, comparedTo: a))
    }
}
