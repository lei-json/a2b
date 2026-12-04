@testable import A2B
import Foundation
import MapStore
import RouteFinder
import Testing

/// The main trip's video script, headless, through `TripModel`. The only app test: it runs the same intents the screens send.
@Test func mainTripVideoScript() async throws {
    let model = try TripModel(launch: LaunchOptions(arguments: ["--start", "276339.9,4685831.3"]))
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

    // Search: "dow 21" finds 2114; private rooms never show, Dow does now it has doors; a query with no match is empty.
    let results = model.searchResults(for: "dow 21", mode: .destination)
    let room = try #require(results.first { if case .room(let room) = $0 { room.number == "2114" } else { false } })
    #expect(model.searchResults(for: "zzz", mode: .destination).isEmpty)
    #expect(model.searchResults(for: "1156", mode: .destination).isEmpty)
    #expect(model.searchResults(for: "dow", mode: .destination).contains { if case .building = $0 { true } else { false } })

    model.pickDestination(room)
    #expect(model.screen == .route)
    #expect(!model.canGo)
    await model.plan()
    #expect(model.canGo)
    #expect(model.options.count == 1)
    let fastest = try #require(model.session?.activeRoute)
    #expect(fastest.path.metrics.timeMS.clockText == "3:50")
    #expect(fastest.path.metrics.outdoorTimeMS.clockText == "1:55")

    // Balanced to show the options, then back to Fastest before Go.
    model.setPreset(.balanced)
    await model.plan()
    #expect(model.options.count == 3)
    model.setPreset(.fastest)
    await model.plan()
    #expect(model.options.count == 1)

    // Wheelchair plans from this start, because the new doors are step-free; then back off before Go.
    model.setWheelchair(true)
    await model.plan()
    #expect(model.planMessage == nil)
    #expect(model.inputs.wheelchair)
    #expect(model.session != nil)
    model.setWheelchair(false)
    await model.plan()
    #expect(model.options.count == 1)

    model.go()
    #expect(model.screen == .navigate)
    #expect(model.session?.state == .started)
    #expect(model.isWaitingForGPS(at: .now))
    #expect(model.hasLaterIndoorLeg && !model.routeEndsOutdoors)

    // The replayed walk moves outdoor steps, then waits at the door for "I'm inside". Each fix arrives when it was taken.
    let route = try #require(model.session?.activeRoute)
    let lastOutdoor = try #require(route.legs.first { $0.mode == .outdoor }).instructions.upperBound - 1
    for fix in route.simulatedWalk() { model.accept(fix, now: fix.sampledAt) }
    #expect(model.session?.stepIndex == lastOutdoor)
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
    #expect(model.notice(at: .now) != nil)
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
