@testable import A2B
import Foundation
import MapStore
import RouteFinder
import Testing

@MainActor
@Test(arguments: [0.49, 0.50])
func weatherThresholdRanksOptionsForAnUnsetPreference(discomfort: Double) async throws {
    let weather = CampusWeather(provider: .fixed(conditions(discomfort: discomfort)))
    let model = try preview(weather: weather)
    await model.plan()

    #expect(model.inputs.preference == nil)
    #expect(model.canGo)
    #expect((model.options.count > 1) == (discomfort >= 0.5))
    let baseline = try #require(model.session?.options.first)

    model.setPreset(.fastest)
    await model.plan()
    #expect(model.inputs.preference?.preset == .fastest)
    #expect(model.options.map(\.route.routeID) == [baseline.routeID])
}

@MainActor
@Test func aTripCanStartDuringWeatherFetch() async throws {
    let (started, start) = AsyncStream<Void>.makeStream()
    let (released, release) = AsyncStream<Void>.makeStream()
    let weather = CampusWeather(provider: WeatherProvider { _, _ in
        start.yield(())
        for await _ in released { break }
        return conditions(discomfort: 0.5)
    })
    defer {
        start.finish()
        release.finish()
    }
    let model = try preview(weather: weather)
    let plan = Task { await model.plan() }
    var starts = started.makeAsyncIterator()
    await starts.next()

    #expect(model.canGo)
    let baseline = try #require(model.session?.activeRoute.routeID)
    model.go()
    release.finish()
    await plan.value

    #expect(model.screen == .navigate)
    #expect(model.session?.activeRoute.routeID == baseline)
    #expect(model.options.count == 1)
}

@MainActor
@Test func aTypedPreferenceUsesTheSameTripAndClearsAtItsEnd() async throws {
    let interpreter = PreferenceInterpreter { request in
        if request.text == "Keep me inside" {
            return Data(#"{"preset":"stay_indoors","destination":"another room"}"#.utf8)
        }
        return Data(#"{"off_topic":true}"#.utf8)
    }
    let model = try preview(interpreter: interpreter)
    await model.plan()
    let trip = try #require(model.session?.id)
    let baseline = try #require(model.session?.options.first)
    let start = model.inputs.start
    let destination = model.inputs.destination

    await model.interpretPreference("Keep me inside")
    #expect(model.inputs.preference?.preset == .stayIndoors)
    #expect(model.session?.activeRoute.routeID == baseline.routeID)
    await model.plan()
    #expect(model.session?.id == trip)
    #expect(model.session?.options.first == baseline)
    #expect(model.inputs.start == start)
    #expect(model.inputs.destination == destination)

    await model.interpretPreference("What's for lunch?")
    #expect(model.inputs.preference?.preset == .stayIndoors)
    model.go()
    model.endTrip()
    #expect(model.inputs.preference == nil)
}

@MainActor
@Test func aPresetTapWinsOverAnInFlightTypedPreference() async throws {
    let (started, start) = AsyncStream<Void>.makeStream()
    let (released, release) = AsyncStream<Void>.makeStream()
    let interpreter = PreferenceInterpreter { _ in
        start.yield(())
        for await _ in released { break }
        return Data(#"{"preset":"stay_indoors"}"#.utf8)
    }
    defer {
        start.finish()
        release.finish()
    }
    let model = try preview(interpreter: interpreter)
    await model.plan()
    let interpreting = Task { await model.interpretPreference("Stay indoors") }
    var starts = started.makeAsyncIterator()
    await starts.next()

    model.setPreset(.fastest)
    release.finish()
    await interpreting.value
    await model.plan()
    #expect(model.inputs.preference == Preference(preset: .fastest))
    #expect(model.options.count == 1)
}

@MainActor
@Test func restoringAPreviewKeepsTheTypedPreferenceAndStartsOnlyAfterGo() async throws {
    let store = testTripStore()
    defer { removeTestTripStore(store) }
    let interpreter = PreferenceInterpreter { _ in Data(#"{"preset":"stay_indoors"}"#.utf8) }
    let first = try preview(interpreter: interpreter, tripStore: store)
    await first.plan()
    await first.interpretPreference("Stay indoors")
    await first.plan()
    let chosen = try #require(first.session?.selectedPathID)

    let reopened = try TripModel(tripStore: store)
    reopened.continueSavedTrip()
    #expect(reopened.screen == .route)
    #expect(reopened.session?.state == .planned)
    #expect(reopened.session?.selectedPathID == chosen)
    #expect(reopened.options == first.options)
    #expect(reopened.inputs.preference?.preset == .stayIndoors)
    #expect(reopened.canGo)
    #expect(!reopened.needsBackgroundLocation)
    reopened.backToHome()
    #expect(try store.load() == nil)
}

@MainActor
@Test func continuingARestoredTripKeepsItsPreferenceAndManualProgress() async throws {
    let store = testTripStore()
    defer { removeTestTripStore(store) }
    let interpreter = PreferenceInterpreter { _ in Data(#"{"preset":"stay_indoors","max_extra_minutes":5}"#.utf8) }
    let first = try preview(interpreter: interpreter, tripStore: store)
    await first.plan()
    await first.interpretPreference("Stay indoors, up to five extra minutes")
    await first.plan()
    first.go()
    first.goInside()
    first.advanceStep()
    let session = try #require(first.session)
    #expect(session.stepIndex > 0)
    #expect(!first.isOutdoors)
    let preference = try #require(first.inputs.preference)

    let reopened = try TripModel(tripStore: store)
    #expect(reopened.savedTripDestination == first.inputs.destination?.name)
    #expect(reopened.session == nil)
    reopened.continueSavedTrip()
    #expect(reopened.screen == .navigate)
    #expect(reopened.inputs.preference == preference)
    #expect(reopened.session?.id == session.id)
    #expect(reopened.session?.activeRoute == session.activeRoute)
    #expect(reopened.session?.stepIndex == session.stepIndex)
    #expect(!reopened.isOutdoors)

    reopened.endTrip()
    #expect(reopened.inputs.preference == nil)
    #expect(try store.load() == nil)
    #expect(try TripModel(tripStore: store).savedTripDestination == nil)
}

@MainActor
@Test func restoreDiscardsExpiredTripsAndWaitsForANewOutdoorFix() async throws {
    let store = testTripStore()
    defer { removeTestTripStore(store) }
    let first = try preview(tripStore: store)
    await first.plan()
    first.go()
    let now = Date.now.addingTimeInterval(10)
    first.checkpointTrip(now: now.addingTimeInterval(-1))
    let reopened = try TripModel(tripStore: store, now: now)
    reopened.continueSavedTrip(now: now)
    #expect(reopened.session?.state == .started)
    #expect(reopened.isWaitingForGPS(at: now))
    let point = try #require(reopened.session?.activeRoute.path.originPoint)

    reopened.accept(LocationFix(point: point, accuracyM: 3, sampledAt: now.addingTimeInterval(-1)), now: now)
    #expect(reopened.latestFix == nil)
    #expect(reopened.session?.state == .started)
    reopened.accept(LocationFix(point: point, accuracyM: 3, sampledAt: now), now: now)
    #expect(reopened.session?.state == .tracking)

    let expired = try TripModel(tripStore: store, now: now.addingTimeInterval(2 * 60 * 60 + 1))
    #expect(expired.savedTripDestination == nil)
    #expect(try store.load() == nil)
}

@MainActor
@Test func continuingAfterAMapUpdateKeepsPreferenceAndAsksForANewStart() async throws {
    let store = testTripStore()
    defer { removeTestTripStore(store) }
    let first = try preview(tripStore: store)
    first.setPreset(.balanced)
    await first.plan()
    first.go()
    let stored = try store.load()
    let snapshot = try #require(stored)
    try store.save(SavedTrip(savedAt: snapshot.savedAt, packageVersion: "old", mapChecksum: "old",
                             destination: snapshot.destination, origin: snapshot.origin, wheelchair: snapshot.wheelchair,
                             preference: snapshot.preference, navigation: snapshot.navigation))

    let reopened = try TripModel(tripStore: store)
    reopened.continueSavedTrip()
    #expect(reopened.screen == .route)
    #expect(reopened.session == nil)
    #expect(reopened.inputs.start == nil)
    #expect(reopened.inputs.destination == first.inputs.destination)
    #expect(reopened.inputs.preference?.preset == .balanced)
    #expect(try store.load() == nil)
}

@MainActor
private func testTripStore() -> TripCheckpointStore {
    TripCheckpointStore(url: FileManager.default.temporaryDirectory.appending(path: "A2B-\(UUID())/active-trip.json"))
}

@MainActor
private func removeTestTripStore(_ store: TripCheckpointStore) {
    try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
}

@MainActor
private func preview(weather: CampusWeather? = nil, interpreter: PreferenceInterpreter? = nil,
                     tripStore: TripCheckpointStore? = nil) throws -> TripModel {
    let model = try TripModel(launch: LaunchOptions(arguments: ["--start", "276339.9,4685831.3"]),
                              weather: weather, preferenceInterpreter: interpreter, tripStore: tripStore)
    model.useCurrentLocation()
    let destination = try #require(model.searchResults(for: "Dow 2114", mode: .destination).first {
        if case .room(let room) = $0 { return room.number == "2114" }
        return false
    })
    model.pickDestination(destination)
    return model
}

private nonisolated func conditions(discomfort: Double) -> WeatherObservation {
    WeatherObservation(observedAt: .now, temperatureC: 10 - discomfort * 20, precipKind: .none, provider: "test")
}
