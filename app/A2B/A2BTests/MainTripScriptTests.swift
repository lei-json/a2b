@testable import A2B
import Foundation
import MapStore
import RouteFinder
import Testing

/// The main trip's video script, headless, through the same `TripModel` intents the screens send.
@MainActor
@Test func mainTripVideoScript() async throws {
    let model = try TripModel(launch: LaunchOptions(arguments: []), archive: SessionArchive(inMemory: true))
    let now = Date.now
    model.acceptReading(.fix(LocationFix(point: demoStart, accuracyM: 5, sampledAt: now)), now: now)
    // GPS picks no start until the user says they're outdoors.
    #expect(model.screen == .start)
    #expect(model.inputs.start == nil)
    // The app can't pick a spot on the map, so no message offers one.
    #expect(UnresolvedReason.noOutdoorPathNearby.appMessage == "You're too far from a mapped path. Choose a room.")
    #expect(UnresolvedReason.invalidCoordinates.appMessage == "We couldn't read that location. Choose a room.")
    #expect(UnresolvedReason.inaccurateFix.appMessage == UnresolvedReason.inaccurateFix.message)

    // Back undoes the choice, so a mistaken indoors or outdoors can be changed.
    model.useCurrentLocation(now: now)
    #expect(model.screen == .home)
    model.chooseStartAgain()
    #expect(model.screen == .start)
    #expect(model.inputs.start == nil)
    model.useCurrentLocation(now: now)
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
    #expect(model.needsBackgroundLocation)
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
    #expect(!model.needsBackgroundLocation)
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

private let demoStart = MapPoint(x: 276339.9, y: 4685831.3)

@MainActor
@Test(arguments: ["inaccurate", "unusable", "timeout"])
func nav3RoomFallbackRequiresAnExplicitGPSRetry(reason: String) throws {
    let model = try TripModel(launch: LaunchOptions(arguments: []), archive: SessionArchive(inMemory: true))
    let now = Date(timeIntervalSinceReferenceDate: 1000)
    model.useCurrentLocation(now: now)
    let goodTime = now.addingTimeInterval(11)
    switch reason {
    case "inaccurate":
        model.acceptReading(.fix(LocationFix(point: demoStart, accuracyM: 20.001, sampledAt: now)), now: now)
    case "unusable":
        model.acceptReading(.unusable, now: now)
    default:
        #expect(model.startStatus(at: now.addingTimeInterval(9.999)) == .finding)
        #expect(model.startStatus(at: now.addingTimeInterval(10)) == .chooseRoom(nil))
    }
    let good = LocationFix(point: demoStart, accuracyM: 20, sampledAt: goodTime)
    model.acceptReading(.fix(good), now: goodTime)
    guard case .chooseRoom = model.startStatus else {
        Issue.record("The later fix should leave the classroom fallback in place")
        return
    }
    #expect(model.inputs.start == nil)
    model.useCurrentLocation(now: goodTime)
    #expect(model.startStatus == .finding)
    #expect(model.inputs.start == nil)
    model.acceptReading(.fix(good), now: goodTime)
    #expect(model.startStatus == .finding)

    let retryTime = goodTime.addingTimeInterval(1)
    model.acceptReading(.fix(LocationFix(point: demoStart, accuracyM: 20, sampledAt: retryTime)), now: retryTime)
    #expect(model.startStatus == .chosen)
    #expect(model.inputs.start?.name == "Current location")
}

@MainActor
@Test func nav3LiveReadingWorkflowEndsBackgroundDeliveryOnArrivalAndRestoresItOnUndo() async throws {
    let model = try TripModel(launch: LaunchOptions(arguments: []), archive: SessionArchive(inMemory: true))
    let now = Date.now
    model.useCurrentLocation(now: now)
    model.acceptReading(.fix(LocationFix(point: demoStart, accuracyM: 5, sampledAt: now)), now: now)
    let building = try #require(model.searchResults(for: "dow", mode: .destination).first {
        if case .building(let building) = $0 { building.buildingID == "DOW" } else { false }
    })
    model.pickDestination(building)
    await model.plan()
    #expect(!model.needsBackgroundLocation)
    model.go()
    #expect(model.needsBackgroundLocation)
    let destination = try #require(model.session?.destinationPoint)

    for second in 1...6 {
        let time = now.addingTimeInterval(Double(second))
        model.acceptReading(.fix(LocationFix(point: destination, accuracyM: 5, sampledAt: time)), now: time)
    }
    #expect(model.session?.events.last?.trigger == .arrivalRule)
    #expect(!model.needsBackgroundLocation)
    model.undoArrival()
    #expect(model.needsBackgroundLocation)
    model.endTrip()
    #expect(!model.needsBackgroundLocation)
}

@MainActor
@Test func nav3UnusableReadingClearsGPSWithoutChangingASelectedStart() throws {
    let model = try TripModel(launch: LaunchOptions(arguments: []), archive: SessionArchive(inMemory: true))
    let now = Date.now
    model.acceptReading(.fix(LocationFix(point: demoStart, accuracyM: 5, sampledAt: now)), now: now)
    model.useCurrentLocation(now: now)
    let selected = try #require(model.inputs.start)

    let unusableAt = now.addingTimeInterval(1)
    model.acceptReading(.unusable, now: unusableAt)
    #expect(model.latestFix == nil)
    #expect(model.inputs.start == selected)

    model.chooseStartAgain()
    model.useCurrentLocation(now: unusableAt)
    #expect(model.startStatus == .chooseRoom(nil))
    #expect(model.inputs.start == nil)
}

@MainActor
@Test func nav3ManualRecoveryStopsUsingGPSAfterAnUnusableReading() async throws {
    let model = try TripModel(launch: LaunchOptions(arguments: []), archive: SessionArchive(inMemory: true))
    let now = Date.now
    model.acceptReading(.fix(LocationFix(point: demoStart, accuracyM: 5, sampledAt: now)), now: now)
    model.useCurrentLocation(now: now)
    let room = try #require(model.searchResults(for: "dow 21", mode: .destination).first {
        if case .room(let room) = $0 { room.number == "2114" } else { false }
    })
    model.pickDestination(room)
    await model.plan()
    model.go()

    let route = try #require(model.session?.activeRoute)
    let point = try #require(route.simulatedWalk().dropFirst(12).first?.point)
    let sampledAt = Date.now
    model.acceptReading(.fix(LocationFix(point: point, accuracyM: 5, sampledAt: sampledAt)), now: sampledAt)
    let active = try #require(model.session)
    #expect(model.isOutdoors)
    let fallback = active.currentStepOrigin
    guard case .resolved(let gpsOrigin) = model.resolver.resolve(reroutePoint: point, constraints: active.constraints) else {
        Issue.record("Expected the cached outdoor fix to be usable before the unusable reading")
        return
    }
    #expect(gpsOrigin.endpoint != fallback.endpoint)

    model.acceptReading(.unusable, now: sampledAt)
    #expect(!model.rerouteFromHere())
    #expect(model.message?.text == "Waiting for GPS. Try again in a moment.")
    #expect(model.session?.events == active.events)

    // Find a report that can produce a replacement from the fallback origin so its origin can be checked.
    let blocked = try #require(route.instructions.first { step in
        let edges = route.edgeIDs(of: step)
        guard !edges.isEmpty else { return false }
        var preview = active
        if case .switched = try? preview.reportUnavailable(.edges(edges), origin: fallback, now: sampledAt, search: model.search) {
            return true
        }
        return false
    })
    model.reportBlocked(blocked)
    #expect(model.session?.activeRoute.routeID != route.routeID)
    #expect(model.session?.activeRoute.origin == fallback.endpoint)
}
