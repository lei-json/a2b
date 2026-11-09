@testable import A2B
import Foundation
import MapStore
import RouteFinder
import Testing

@MainActor private func until(_ what: Comment, _ condition: () -> Bool) async throws {
    for _ in 0..<600 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
    #expect(condition(), what)
}

/// The main trip's video script, headless, through `TripModel`. The only app test: it runs the same intents the screens send.
@MainActor @Test func mainTripVideoScript() async throws {
    var launch = LaunchOptions(arguments: ["--start", "276335,4685821"])
    launch.replaySpeed = 100
    let model = try TripModel(launch: launch)
    model.beginLocating()
    // GPS picks no start until the user says they're outdoors.
    #expect(model.screen == .start)
    #expect(model.inputs.start == nil)
    // The app can't pick a spot on the map, so no message offers one.
    #expect(UnresolvedReason.noOutdoorPathNearby.appMessage == "You're too far from a mapped path. Choose a room.")
    #expect(UnresolvedReason.invalidCoordinates.appMessage == "We couldn't read that location. Choose a room.")
    #expect(UnresolvedReason.inaccurateFix.appMessage == UnresolvedReason.inaccurateFix.message)

    // Back undoes the choice, so a mistaken indoors or outdoors can be changed.
    model.useCurrentLocation()
    #expect(model.screen == .home)
    model.chooseStartAgain()
    #expect(model.screen == .start)
    #expect(model.inputs.start == nil)
    model.useCurrentLocation()
    #expect(model.screen == .home)
    #expect(model.startStatus == .chosen)

    // Search: "dow 21" finds 2114; private rooms and Dow never show; a query with no match is empty.
    let results = model.searchResults(for: "dow 21", mode: .destination)
    let room = try #require(results.first { if case .room(let room) = $0 { room.number == "2114" } else { false } })
    #expect(model.searchResults(for: "zzz", mode: .destination).isEmpty)
    #expect(model.searchResults(for: "1156", mode: .destination).isEmpty)
    #expect(!model.searchResults(for: "dow", mode: .destination).contains { if case .building = $0 { true } else { false } })

    model.pickDestination(room)
    #expect(model.screen == .route)
    #expect(!model.canGo)
    await model.plan()
    #expect(model.canGo)
    #expect(model.options.count == 1)
    let fastest = try #require(model.session?.activeRoute)
    #expect(TripFormat.clock(fastest.path.metrics.timeMS) == "3:43")
    #expect(TripFormat.clock(fastest.path.metrics.outdoorTimeMS) == "1:48")

    // Balanced to show the options, then back to Fastest before Go.
    model.setPreset(.balanced)
    await model.plan()
    #expect(model.options.count == 2)
    model.setPreset(.fastest)
    await model.plan()
    #expect(model.options.count == 1)

    // Wheelchair fails from this start: it keeps its message and goes back to its old value.
    model.setWheelchair(true)
    await model.plan()
    #expect(model.planMessage != nil)
    #expect(!model.inputs.wheelchair)
    #expect(model.session != nil)

    model.go()
    #expect(model.screen == .navigate)
    #expect(model.session?.state == .started)
    #expect(model.isWaitingForGPS(at: .now))
    #expect(model.hasLaterIndoorLeg && !model.routeEndsOutdoors)

    // The replayed walk moves outdoor steps, then waits at the door for "I'm inside".
    let lastOutdoor = try #require(model.session?.activeRoute.legs.first { $0.mode == .outdoor }).instructions.upperBound - 1
    try await until("the walk reaches the door") { model.session?.stepIndex == lastOutdoor }
    #expect(model.session?.state == .tracking)
    #expect(model.isOutdoors)
    model.goInside()
    #expect(!model.isOutdoors)
    #expect(model.session?.currentInstruction.kind == .enterBuilding)

    // Tap to "Turn right toward room 1540", block it, and see the route change.
    while model.session?.currentInstruction.text.contains("1540") == false, model.session?.isOnFinalStep == false { model.advanceStep() }
    let blocked = try #require(model.session?.currentInstruction)
    #expect(blocked.text.contains("1540"))
    let before = model.session?.activeRoute.routeID
    model.reportBlocked(blocked)
    #expect(model.session?.activeRoute.routeID != before)
    #expect(model.notice != nil)
    #expect(model.session?.constraints.excludedEdges.isEmpty == false)

    // Tap through to the last step; arrive, undo, arrive, finish.
    while model.session?.isOnFinalStep == false { model.advanceStep() }
    #expect(model.message == nil)
    model.arrive()
    #expect(model.screen == .arrival)
    model.undoArrival()
    #expect(model.screen == .navigate)
    #expect(model.session?.isOnFinalStep == true)
    model.arrive()
    model.finishTrip()
    #expect(model.screen == .start)
    #expect(model.session == nil)
    #expect(model.inputs.start == nil)

    // Indoors the trip opens on the first hallway walk, not on the start room the user just picked.
    let startRoom = try #require(model.graph.directory.rooms.first { $0.roomID == "GGBL-1332" })
    model.pickStart(startRoom)
    #expect(model.screen == .home)
    model.pickDestination(room)
    await model.plan()
    model.go()
    #expect(model.session?.stepIndex == 1)
    #expect(model.session?.currentInstruction.kind != .start)
    #expect(model.session?.currentInstruction.landmark?.number != "1332")
    #expect(model.session?.lastConfirmedLandmark?.number == "1332")
}
