import Foundation
import Testing
@testable import RouteFinder

@Suite("RANK-1 Preset Model Tests")
struct Rank1PresetTests {

    // MARK: - Base Presets Without Modifiers

    @Test("Fastest with no modifiers yields baseline-only and suppresses weather trigger")
    func testFastestPure() {
        let pref = Preference(preset: .fastest)
        #expect(!pref.hasModifiers)

        let weights = WeightCalculator.compute(preference: pref, transitEnabled: false)
        #expect(weights.outdoorWeight == 0.0)
        #expect(weights.floorWeightSeconds == 0.0)
        #expect(weights.stairWeightSeconds == 0.0)
        #expect(weights.busPenaltySeconds == 0.0)
        #expect(weights.outdoorFilter == nil)
        #expect(weights.maxExtraSeconds == nil)
        #expect(weights.baselineOnly == true)
        #expect(weights.suppressesWeatherTrigger == true)
    }

    @Test("Balanced base weights match published table §4.8.11")
    func testBalancedBase() {
        let pref = Preference(preset: .balanced)
        let weights = WeightCalculator.compute(preference: pref, transitEnabled: false)

        #expect(weights.outdoorWeight == 1.0)
        #expect(weights.floorWeightSeconds == 20.0)
        #expect(weights.stairWeightSeconds == 5.0)
        #expect(weights.busPenaltySeconds == 0.0)
        #expect(weights.outdoorFilter == nil)
        #expect(weights.maxExtraSeconds == nil)
        #expect(weights.baselineOnly == false)
        #expect(weights.suppressesWeatherTrigger == false)
    }

    @Test("Stay Indoors implies outdoorFilter none and outdoor weight 4.0")
    func testStayIndoorsBase() {
        let pref = Preference(preset: .stayIndoors)
        let weights = WeightCalculator.compute(preference: pref, transitEnabled: false)

        #expect(weights.outdoorWeight == 4.0)
        #expect(weights.floorWeightSeconds == 20.0)
        #expect(weights.stairWeightSeconds == 5.0)
        #expect(weights.busPenaltySeconds == 0.0)
        #expect(weights.outdoorFilter == OutdoorTolerance.none)
        #expect(weights.maxExtraSeconds == nil)
        #expect(weights.baselineOnly == false)
    }

    @Test("Avoid Bus applies 300s penalty only when bus trips are enabled")
    func testAvoidBusTransitGate() {
        let pref = Preference(preset: .avoidBus)

        // When transit enabled (SG1 active)
        let enabledWeights = WeightCalculator.compute(preference: pref, transitEnabled: true)
        #expect(enabledWeights.outdoorWeight == 1.0)
        #expect(enabledWeights.floorWeightSeconds == 20.0)
        #expect(enabledWeights.stairWeightSeconds == 5.0)
        #expect(enabledWeights.busPenaltySeconds == 300.0)

        // When transit disabled (default in Skeletal/MVP)
        let disabledWeights = WeightCalculator.compute(preference: pref, transitEnabled: false)
        #expect(disabledWeights.outdoorWeight == 1.0)
        #expect(disabledWeights.floorWeightSeconds == 20.0)
        #expect(disabledWeights.stairWeightSeconds == 5.0)
        #expect(disabledWeights.busPenaltySeconds == 0.0) // Degrades cleanly to Balanced
    }

    // MARK: - Modifiers on Presets

    @Test("Outdoor tolerance low doubles outdoor weight")
    func testOutdoorToleranceLow() {
        let balancedPref = Preference(preset: .balanced, outdoorTolerance: .low)
        let balancedWeights = WeightCalculator.compute(preference: balancedPref)
        #expect(balancedWeights.outdoorWeight == 2.0)
        #expect(balancedWeights.outdoorFilter == .low)

        let indoorPref = Preference(preset: .stayIndoors, outdoorTolerance: .low)
        let indoorWeights = WeightCalculator.compute(preference: indoorPref)
        #expect(indoorWeights.outdoorWeight == 8.0)
        #expect(indoorWeights.outdoorFilter == .low) // Explicit .low overrides implicit .none
    }

    @Test("Fewer floor changes triples floor weight")
    func testFewerFloorChanges() {
        let pref = Preference(preset: .balanced, fewerFloorChanges: true)
        let weights = WeightCalculator.compute(preference: pref)

        #expect(weights.floorWeightSeconds == 60.0)
        #expect(weights.stairWeightSeconds == 5.0) // Stair weight stays unchanged
        #expect(weights.outdoorWeight == 1.0)
    }

    @Test("Max extra minutes clamps and converts to seconds")
    func testMaxExtraMinutes() {
        let pref = Preference(preset: .balanced, maxExtraMinutes: 3)
        let weights = WeightCalculator.compute(preference: pref)
        #expect(weights.maxExtraSeconds == 180.0)

        // Clamping check: 0 to 15
        let clampedHigh = Preference(preset: .balanced, maxExtraMinutes: 25)
        #expect(clampedHigh.maxExtraMinutes == 15)

        let clampedLow = Preference(preset: .balanced, maxExtraMinutes: -5)
        #expect(clampedLow.maxExtraMinutes == 0)
    }

    @Test("Fastest with modifiers keeps zero weights but enables alternative search")
    func testFastestWithModifiers() {
        let pref = Preference(preset: .fastest, maxExtraMinutes: 2, outdoorTolerance: .low, fewerFloorChanges: true)
        #expect(pref.hasModifiers)

        let weights = WeightCalculator.compute(preference: pref)
        #expect(weights.outdoorWeight == 0.0) // 0 * 2 = 0
        #expect(weights.floorWeightSeconds == 0.0) // 0 * 3 = 0
        #expect(weights.stairWeightSeconds == 0.0)
        #expect(weights.maxExtraSeconds == 120.0)
        #expect(weights.baselineOnly == false) // Modifiers request options
        #expect(weights.suppressesWeatherTrigger == false)
    }

    // MARK: - Preference Record & Persistence

    @Test("Preference round-trips through PreferenceRecord")
    func testPreferenceRecordRoundTrip() {
        let pref = Preference(
            preset: .stayIndoors,
            maxExtraMinutes: 4,
            outdoorTolerance: .low,
            fewerFloorChanges: true,
            scope: .today,
            expiresAt: Date(timeIntervalSince1970: 1700000000),
            source: .typed,
            rawText: "keep me inside"
        )

        let record = PreferenceRecord(preference: pref)
        #expect(record.preset == .stayIndoors)
        #expect(record.maxExtraMinutes == 4)
        #expect(record.outdoorTolerance == .low)
        #expect(record.fewerFloorChanges == true)
        #expect(record.scope == .today)
        #expect(record.source == .typed)
        #expect(record.rawText == "keep me inside")

        let reconstructed = record.preference
        #expect(reconstructed == pref)
    }

    @Test("Preference encodes and decodes via JSON")
    func testPreferenceCodable() throws {
        let pref = Preference(
            preset: .balanced,
            maxExtraMinutes: 5,
            outdoorTolerance: OutdoorTolerance.none,
            fewerFloorChanges: true,
            scope: .untilChanged,
            source: .presetButton
        )

        let data = try JSONEncoder().encode(pref)
        let decoded = try JSONDecoder().decode(Preference.self, from: data)
        #expect(decoded == pref)
    }

    // MARK: - Expiration & Lifetime

    @Test("PreferenceLifetime computes expiration for today at midnight")
    func testLifetimeToday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Detroit")!

        let referenceDate = calendar.date(from: DateComponents(year: 2026, month: 10, day: 29, hour: 14, minute: 30))!
        let expiresAt = PreferenceLifetime.computeExpiration(scope: .today, referenceDate: referenceDate, calendar: calendar)

        #expect(expiresAt != nil)
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: expiresAt!)
        #expect(comps.year == 2026)
        #expect(comps.month == 10)
        #expect(comps.day == 29)
        #expect(comps.hour == 23)
        #expect(comps.minute == 59)
        #expect(comps.second == 59)

        let pref = Preference(preset: .balanced, scope: .today, expiresAt: expiresAt)
        let beforeMidnight = calendar.date(from: DateComponents(year: 2026, month: 10, day: 29, hour: 23, minute: 0))!
        #expect(!PreferenceLifetime.isExpired(preference: pref, currentDate: beforeMidnight))

        let afterMidnight = calendar.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 0, minute: 1))!
        #expect(PreferenceLifetime.isExpired(preference: pref, currentDate: afterMidnight))
    }

    @Test("UntilChanged scope never expires")
    func testLifetimeUntilChanged() {
        let expiresAt = PreferenceLifetime.computeExpiration(scope: .untilChanged)
        #expect(expiresAt == nil)

        let pref = Preference(preset: .fastest, scope: .untilChanged, expiresAt: expiresAt)
        let futureDate = Date().addingTimeInterval(86400 * 365)
        #expect(!PreferenceLifetime.isExpired(preference: pref, currentDate: futureDate))
    }
}
