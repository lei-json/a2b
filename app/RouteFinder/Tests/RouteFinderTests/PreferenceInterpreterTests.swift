import Foundation
import Testing
@testable import RouteFinder

struct PreferenceInterpreterTests {
    @Test("Typed preferences send the input and current ranking fields only")
    func requestDoesNotLeakTripMetadata() async throws {
        let current = Preference(
            preset: .stayIndoors, maxExtraMinutes: 5, outdoorTolerance: .low,
            fewerFloorChanges: true, scope: .today, expiresAt: .now,
            source: .typed, rawText: "Previous private input"
        )
        let interpreter = PreferenceInterpreter { request in
            let data = try JSONEncoder().encode(request)
            let encoded = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let fields = try #require(encoded["current"] as? [String: Any])
            #expect(Set(encoded.keys) == ["text", "current"])
            #expect(Set(fields.keys) == ["preset", "max_extra_minutes", "outdoor_tolerance", "fewer_floor_changes"])
            #expect(encoded["text"] as? String == String(repeating: "a", count: 200))
            #expect(fields["preset"] as? String == "stay_indoors")
            #expect(fields["max_extra_minutes"] as? Int == 5)
            return Data(#"{"preset":"balanced"}"#.utf8)
        }
        let result = await interpreter.interpret(" " + String(repeating: "a", count: 210) + " ", current: current)
        #expect(result?.preset == .balanced)
    }

    @Test("A valid preset survives an unknown field and conflicting modifiers apply for this trip")
    func validatesReply() async throws {
        let interpreter = PreferenceInterpreter { _ in
            Data(#"{"preset":"fastest","scope":"today","origin":"somewhere else","outdoor_tolerance":"none","fewer_floor_changes":"no","max_extra_minutes":9223372036854775808}"#.utf8)
        }
        let interpreted = await interpreter.interpret("Fastest, but indoors", current: nil)
        let result = try #require(interpreted)
        #expect(result.preset == .fastest)
        #expect(result.outdoorTolerance == OutdoorTolerance.none)
        #expect(result.maxExtraMinutes == 15)
        #expect(!result.fewerFloorChanges)
        #expect(result.scope == .thisTrip)
        #expect(result.expiresAt == nil)
        #expect(result.source == .typed)
        #expect(result.rawText == nil)
    }

    @Test("Modifier-only replies merge over the active preset and explicit presets replace it")
    func handlesFollowUp() async throws {
        let current = Preference(preset: .stayIndoors, maxExtraMinutes: 5, fewerFloorChanges: true)
        let modifier = PreferenceInterpreter { _ in
            Data(#"{"preset":"avoid_bus","max_extra_minutes":-2,"fewer_floor_changes":false}"#.utf8)
        }
        let interpreted = await modifier.interpret("No extra minutes, stairs are fine", current: current)
        let updated = try #require(interpreted)
        #expect(updated.preset == .stayIndoors)
        #expect(updated.maxExtraMinutes == 0)
        #expect(!updated.fewerFloorChanges)

        let preset = PreferenceInterpreter { _ in Data(#"{"preset":"fastest"}"#.utf8) }
        let replaced = await preset.interpret("Actually fastest is fine", current: updated)
        let reset = try #require(replaced)
        #expect(reset.preset == .fastest)
        #expect(!reset.hasModifiers)
    }

    @Test("Unsupported, off-topic or malformed replies leave the preference alone", arguments: [
        #"{"preset":"avoid_bus"}"#,
        #"{"preset":"invalid","max_extra_minutes":2.5,"outdoor_tolerance":true}"#,
        #"{"off_topic":true,"preset":"balanced"}"#,
        #"{"clarifying_question":"Which route?"}"#,
        #"{"source":"typed","scope":"today"}"#,
        #"["balanced"]"#,
        #"{"preset":"balanced""#
    ])
    func ignoresBadReplies(reply: String) async {
        let interpreter = PreferenceInterpreter { _ in Data(reply.utf8) }
        let current = Preference(preset: .stayIndoors)
        let interpreted = await interpreter.interpret("Text", current: current)
        #expect(interpreted == nil)
    }

    @Test("A provider failure leaves the preference alone")
    func failsSoft() async {
        let failure = PreferenceInterpreter { _ in throw CancellationError() }
        let failed = await failure.interpret("Balance this trip", current: nil)
        #expect(failed == nil)
    }

    @Test("Accepts a provider reply after the former four-second deadline")
    func acceptsSlowProviderReply() async {
        let interpreter = PreferenceInterpreter { _ in
            try await Task.sleep(for: .milliseconds(4_200))
            return Data(#"{"preset":"balanced"}"#.utf8)
        }
        let result = await interpreter.interpret("Balance this trip", current: nil)
        #expect(result?.preset == .balanced)
    }
}
