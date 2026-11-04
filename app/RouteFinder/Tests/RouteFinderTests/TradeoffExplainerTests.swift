import Foundation
import Testing
@testable import RouteFinder

@Suite("RANK-5 Tradeoff Explainer Tests")
struct TradeoffExplainerTests {

    let fastestRoute = RouteCandidate(
        id: "R_FASTEST",
        timeSeconds: 300.0,
        outdoorTimeSeconds: 120.0,
        floorChanges: 2,
        stairFloors: 2,
        isBaseline: true
    )

    // MARK: - Time Rounding & Differences

    @Test("Difference under 30s reads 'about the same time'")
    func testTimeUnder30Seconds() {
        let sameTimeCandidate = RouteCandidate(
            id: "R1",
            timeSeconds: 315.0, // +15s
            outdoorTimeSeconds: 120.0,
            floorChanges: 2
        )
        let explanation = TradeoffExplainer.explain(
            candidate: sameTimeCandidate,
            fastest: fastestRoute
        )
        #expect(explanation == "about the same time")
    }

    @Test("Difference of 0s reads 'about the same time'")
    func testTimeZeroSeconds() {
        let explanation = TradeoffExplainer.explain(
            candidate: fastestRoute,
            fastest: fastestRoute
        )
        #expect(explanation == "about the same time")
    }

    @Test("Difference between 30s and 89s reads '+1 min'")
    func testTime30To89Seconds() {
        let candidate30 = RouteCandidate(
            id: "R30",
            timeSeconds: 330.0, // +30s
            outdoorTimeSeconds: 120.0,
            floorChanges: 2
        )
        #expect(TradeoffExplainer.explain(candidate: candidate30, fastest: fastestRoute) == "+1 min")

        let candidate60 = RouteCandidate(
            id: "R60",
            timeSeconds: 360.0, // +60s
            outdoorTimeSeconds: 120.0,
            floorChanges: 2
        )
        #expect(TradeoffExplainer.explain(candidate: candidate60, fastest: fastestRoute) == "+1 min")

        let candidate89 = RouteCandidate(
            id: "R89",
            timeSeconds: 389.0, // +89s
            outdoorTimeSeconds: 120.0,
            floorChanges: 2
        )
        #expect(TradeoffExplainer.explain(candidate: candidate89, fastest: fastestRoute) == "+1 min")
    }

    @Test("Difference of 90s to 149s reads '+2 min'")
    func testTime90To149Seconds() {
        let candidate90 = RouteCandidate(
            id: "R90",
            timeSeconds: 390.0, // +90s
            outdoorTimeSeconds: 120.0,
            floorChanges: 2
        )
        #expect(TradeoffExplainer.explain(candidate: candidate90, fastest: fastestRoute) == "+2 min")

        let candidate149 = RouteCandidate(
            id: "R149",
            timeSeconds: 449.0, // +149s
            outdoorTimeSeconds: 120.0,
            floorChanges: 2
        )
        #expect(TradeoffExplainer.explain(candidate: candidate149, fastest: fastestRoute) == "+2 min")
    }

    @Test("Negative time difference reads '-N min'")
    func testNegativeTimeDifference() {
        let slowerReference = RouteCandidate(
            id: "R_SLOW",
            timeSeconds: 400.0,
            outdoorTimeSeconds: 120.0,
            floorChanges: 2
        )
        let fasterCandidate = RouteCandidate(
            id: "R_FAST",
            timeSeconds: 340.0, // -60s -> -1 min
            outdoorTimeSeconds: 120.0,
            floorChanges: 2
        )
        #expect(TradeoffExplainer.explain(candidate: fasterCandidate, fastest: slowerReference) == "-1 min")
    }

    // MARK: - Outdoor Portion

    @Test("Zero outdoor time reads 'all indoors'")
    func testAllIndoors() {
        let indoorCandidate = RouteCandidate(
            id: "R_INDOOR",
            timeSeconds: 360.0, // +60s -> +1 min
            outdoorTimeSeconds: 0.0, // all indoors
            floorChanges: 2
        )
        let explanation = TradeoffExplainer.explain(
            candidate: indoorCandidate,
            fastest: fastestRoute
        )
        #expect(explanation == "+1 min, all indoors")
    }

    @Test("Candidate going outside when fastest is all indoors reads 'N min outside'")
    func testOutsideFromIndoorFastest() {
        let indoorFastest = RouteCandidate(
            id: "R_INDOOR_FAST",
            timeSeconds: 300.0,
            outdoorTimeSeconds: 0.0,
            floorChanges: 2
        )
        let outdoorCandidate = RouteCandidate(
            id: "R_OUT",
            timeSeconds: 360.0, // +60s -> +1 min
            outdoorTimeSeconds: 120.0, // 2 min outside
            floorChanges: 2
        )
        let explanation = TradeoffExplainer.explain(
            candidate: outdoorCandidate,
            fastest: indoorFastest
        )
        #expect(explanation == "+1 min, 2 min outside")
    }

    @Test("Candidate with less outdoor time than fastest reads 'N min less outside'")
    func testLessOutside() {
        let heavyOutdoorFastest = RouteCandidate(
            id: "R_HEAVY_OUT",
            timeSeconds: 300.0,
            outdoorTimeSeconds: 240.0, // 4 min
            floorChanges: 2
        )
        let lessOutdoorCandidate = RouteCandidate(
            id: "R_LESS_OUT",
            timeSeconds: 360.0, // +1 min
            outdoorTimeSeconds: 120.0, // 2 min outside (2 min less)
            floorChanges: 2
        )
        let explanation = TradeoffExplainer.explain(
            candidate: lessOutdoorCandidate,
            fastest: heavyOutdoorFastest
        )
        #expect(explanation == "+1 min, 2 min less outside")
    }

    // MARK: - Floor Changes

    @Test("Fewer floor changes reads '1 fewer floor change' or 'N fewer floor changes'")
    func testFewerFloorChanges() {
        let oneFewer = RouteCandidate(
            id: "R_ONE_FEWER",
            timeSeconds: 420.0, // +120s -> +2 min
            outdoorTimeSeconds: 120.0,
            floorChanges: 1 // 1 fewer than fastestRoute (2)
        )
        #expect(TradeoffExplainer.explain(candidate: oneFewer, fastest: fastestRoute) == "+2 min, 1 fewer floor change")

        let twoFewer = RouteCandidate(
            id: "R_TWO_FEWER",
            timeSeconds: 420.0,
            outdoorTimeSeconds: 120.0,
            floorChanges: 0 // 2 fewer than fastestRoute (2)
        )
        #expect(TradeoffExplainer.explain(candidate: twoFewer, fastest: fastestRoute) == "+2 min, 2 fewer floor changes")
    }

    @Test("More floor changes reads '+1 floor change' or '+N floor changes'")
    func testMoreFloorChanges() {
        let oneMore = RouteCandidate(
            id: "R_ONE_MORE",
            timeSeconds: 360.0, // +1 min
            outdoorTimeSeconds: 120.0,
            floorChanges: 3 // +1 floor change
        )
        #expect(TradeoffExplainer.explain(candidate: oneMore, fastest: fastestRoute) == "+1 min, +1 floor change")

        let twoMore = RouteCandidate(
            id: "R_TWO_MORE",
            timeSeconds: 360.0, // +1 min
            outdoorTimeSeconds: 120.0,
            floorChanges: 4 // +2 floor changes
        )
        #expect(TradeoffExplainer.explain(candidate: twoMore, fastest: fastestRoute) == "+1 min, +2 floor changes")
    }

    // MARK: - Metric Difference Numbers Verification

    @Test("Every number in explanation equals the metric difference from the fastest option")
    func testEveryNumberEqualsMetricDifference() {
        // Candidate: +120s time (+2 min), 240s outdoor when fastest has 120s (2 min outside), 0 floors when fastest has 2 (2 fewer floor changes)
        let candidate = RouteCandidate(
            id: "R_NUMS",
            timeSeconds: 420.0,
            outdoorTimeSeconds: 240.0,
            floorChanges: 0
        )
        let explanation = TradeoffExplainer.explain(candidate: candidate, fastest: fastestRoute)
        #expect(explanation == "+2 min, 2 min outside, 2 fewer floor changes")

        // Parse all integers from explanation
        let numbers = explanation
            .components(separatedBy: CharacterSet.decimalDigits.inverted)
            .compactMap(Int.init)

        #expect(!numbers.isEmpty)
        for num in numbers {
            #expect(num == 2)
        }
    }

    // MARK: - Combined Clauses

    @Test("Combined time, all indoors, and fewer floor changes")
    func testCombinedAllClauses() {
        let combinedCandidate = RouteCandidate(
            id: "R_COMBO",
            timeSeconds: 360.0, // +1 min
            outdoorTimeSeconds: 0.0, // all indoors
            floorChanges: 1 // 1 fewer floor change
        )
        let explanation = TradeoffExplainer.explain(
            candidate: combinedCandidate,
            fastest: fastestRoute
        )
        #expect(explanation == "+1 min, all indoors, 1 fewer floor change")
    }

    // MARK: - Weather Reason Prefixes (MVP)

    @Test("Weather trigger cold prefix 'Cold today:'")
    func testWeatherTriggerCold() {
        let coldWeather = WeatherContext(
            status: .fresh,
            temperatureC: -4.0,
            feelsLikeC: -5.0, // cold = (10 - (-5)) / 20 = 0.75
            precipKind: .none,
            discomfort: 0.75
        )
        let indoorCandidate = RouteCandidate(
            id: "R_INDOOR",
            timeSeconds: 360.0,
            outdoorTimeSeconds: 0.0,
            floorChanges: 2
        )
        let explanation = TradeoffExplainer.explain(
            candidate: indoorCandidate,
            fastest: fastestRoute,
            trigger: .weather,
            weather: coldWeather
        )
        #expect(explanation == "Cold today: +1 min, all indoors")
    }

    @Test("Weather trigger rain prefix 'Rain now:'")
    func testWeatherTriggerRain() {
        let rainyWeather = WeatherContext(
            status: .fresh,
            temperatureC: 15.0,
            feelsLikeC: 15.0,
            precipKind: .rain,
            precipIntensity: .moderate, // precip = 0.6
            discomfort: 0.6
        )
        let candidate = RouteCandidate(
            id: "R_INDOOR",
            timeSeconds: 310.0, // +10s -> about the same time
            outdoorTimeSeconds: 0.0, // all indoors
            floorChanges: 2
        )
        let explanation = TradeoffExplainer.explain(
            candidate: candidate,
            fastest: fastestRoute,
            trigger: .weather,
            weather: rainyWeather
        )
        #expect(explanation == "Rain now: about the same time, all indoors")
    }

    @Test("Weather trigger hot prefix 'Hot today:'")
    func testWeatherTriggerHot() {
        let hotWeather = WeatherContext(
            status: .fresh,
            temperatureC: 33.0,
            feelsLikeC: 33.0, // heat = (33 - 27) / 8 = 0.75
            precipKind: .none,
            discomfort: 0.75
        )
        let candidate = RouteCandidate(
            id: "R_INDOOR",
            timeSeconds: 420.0, // +2 min
            outdoorTimeSeconds: 0.0, // all indoors
            floorChanges: 2
        )
        let explanation = TradeoffExplainer.explain(
            candidate: candidate,
            fastest: fastestRoute,
            trigger: .weather,
            weather: hotWeather
        )
        #expect(explanation == "Hot today: +2 min, all indoors")
    }

    @Test("Weather trigger wind prefix 'Windy:'")
    func testWeatherTriggerWind() {
        let windyWeather = WeatherContext(
            status: .fresh,
            temperatureC: 18.0,
            feelsLikeC: 18.0,
            precipKind: .none,
            windMps: 15.0, // wind = (15 - 8) / 10 = 0.7 -> clamped to 0.3
            discomfort: 0.3
        )
        let candidate = RouteCandidate(
            id: "R_INDOOR",
            timeSeconds: 360.0,
            outdoorTimeSeconds: 0.0,
            floorChanges: 2
        )
        let explanation = TradeoffExplainer.explain(
            candidate: candidate,
            fastest: fastestRoute,
            trigger: .weather,
            weather: windyWeather
        )
        #expect(explanation == "Windy: +1 min, all indoors")
    }

    @Test("Preference trigger does NOT add weather prefix even with bad weather context")
    func testPreferenceTriggerOmitsWeatherPrefix() {
        let badWeather = WeatherContext(
            status: .fresh,
            temperatureC: -10.0,
            feelsLikeC: -10.0,
            discomfort: 1.0
        )
        let indoorCandidate = RouteCandidate(
            id: "R_INDOOR",
            timeSeconds: 360.0,
            outdoorTimeSeconds: 0.0,
            floorChanges: 2
        )
        let explanation = TradeoffExplainer.explain(
            candidate: indoorCandidate,
            fastest: fastestRoute,
            trigger: .preference,
            weather: badWeather
        )
        #expect(explanation == "+1 min, all indoors")
        #expect(!explanation.contains("Cold today:"))
    }

    // MARK: - Integration with RouteRankingEngine

    @Test("RouteRankingEngine.rankSync populates explanations matching metrics")
    func testRankingEnginePopulatesExplanations() {
        let coldWeather = WeatherContext(
            status: .fresh,
            temperatureC: -5.0,
            feelsLikeC: -5.0,
            discomfort: 0.8
        )
        let altIndoor = RouteCandidate(
            id: "ALT_INDOOR",
            timeSeconds: 360.0,
            outdoorTimeSeconds: 0.0,
            floorChanges: 2
        )

        let result = RouteRankingEngine.rankSync(
            tripId: "T_TEST",
            baseline: fastestRoute, // 300s, 120s out, 2 floors
            alternatives: [altIndoor], // 360s, 0s out, 2 floors
            preference: nil,
            weather: coldWeather // Fresh discomfort 0.8 -> triggers weather ranking
        )

        #expect(result.status == .ranked)
        #expect(result.trigger == .weather)
        #expect(result.options.count >= 2)

        // Verify every option has an explanation
        for opt in result.options {
            #expect(opt.explanation != nil)
            #expect(!opt.explanation!.isEmpty)
        }

        // The indoor alternative explanation should start with "Cold today:" and mention "+1 min, all indoors"
        let indoorOpt = result.options.first { $0.routeId == "ALT_INDOOR" }
        #expect(indoorOpt != nil)
        #expect(indoorOpt?.explanation == "Cold today: +1 min, all indoors")
    }
}
