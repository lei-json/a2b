import Foundation
import MapStore
import Observation
import RouteFinder

/// How this launch gets its positions. Launch arguments are lost on a home-screen relaunch, which returns the app to
/// live GPS, so replay clips must be started from Xcode.
struct LaunchOptions {
    var fixedStart: MapPoint?
    var logsWalk = false

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        // Xcode passes a scheme argument with spaces as separate words only sometimes, so both spellings work.
        let words = arguments.flatMap { $0.split(separator: " ").map(String.init) }
        func value(after flag: String) -> String? {
            words.firstIndex(of: flag).flatMap { words.indices.contains($0 + 1) ? words[$0 + 1] : nil }
        }
        let coordinates = value(after: "--start")?.split(separator: ",").compactMap { Double($0) } ?? []
        fixedStart = coordinates.count == 2 ? MapPoint(x: coordinates[0], y: coordinates[1]) : nil
        logsWalk = words.contains("--log-walk")
    }
}

enum Screen {
    case start, home, route, navigate, arrival
}

enum StartStatus: Equatable {
    /// Nothing picked yet. GPS doesn't pick a start on its own, because a fix indoors is unreliable and would look trusted.
    case unchosen
    case finding
    case chooseRoom(String?)
    case chosen
}

enum TripPlace: Hashable, Codable {
    case room(Room)
    /// A building comes back from the resolver with no room, so the name has to be kept from the suggestion.
    case building(id: String, name: String)

    var name: String {
        switch self {
        case .room(let room): "Room \(room.number)"
        case .building(_, let name): name
        }
    }
}

struct TripStart: Equatable, Codable {
    let endpoint: ResolvedEndpoint
    let name: String
}

struct TripInputs: Equatable, Codable {
    var start: TripStart?
    var destination: TripPlace?
    var preset = Preset.fastest
    var wheelchair = false
}

struct TripMessage: Equatable {
    enum Action: Equatable {
        case chooseLocation, chooseDoor, arrive
    }

    let text: String
    var action: Action?
}

enum SearchMode: String, Identifiable {
    /// `indoorStart` is the start picker without "Current location", for someone who said they're inside.
    case destination, start, indoorStart
    var id: String { rawValue }
}

@Observable
final class TripModel {
    /// Listed rather than read from `Preset.allCases`, which also holds Avoid Bus.
    static let presets: [(preset: Preset, title: String)] = [(.fastest, "Fastest"), (.balanced, "Balanced"), (.stayIndoors, "Stay Indoors")]
    private static let positioning = NavigationSession.Positioning(outdoor: true, indoor: false)
    private static let findingTimeout: TimeInterval = 10
    private static let noticeDuration: TimeInterval = 5
    private static let failedCall = "That didn't work. Try again."

    @ObservationIgnored let graph: MapGraph
    @ObservationIgnored let search: RouteSearch
    @ObservationIgnored let resolver: EndpointResolver
    @ObservationIgnored let edgesByID: [Int: MapStore.Edge]
    /// Each building's doors, named as `suggestions` names them. The IDs are never shown.
    @ObservationIgnored let doors: [String: [(label: String, entranceID: String)]]
    @ObservationIgnored private let launch: LaunchOptions
    @ObservationIgnored private let archive: SessionArchive

    private(set) var inputs = TripInputs()
    private(set) var options: [NavigationSession.RankedRoute] = []
    private(set) var session: NavigationSession?
    private(set) var latestFix: LocationFix?
    private(set) var startStatus = StartStatus.unchosen
    private var notice: String?
    /// Nothing fires when these pass, so the views re-check them with a `TimelineView` scheduled at each one. GPS stays
    /// silent with no signal, which is why "Finding your location" ends on the clock rather than on an event.
    private(set) var noticeDeadline = Date.distantPast
    private(set) var findingDeadline = Date.distantFuture
    private(set) var message: TripMessage?
    private(set) var planMessage: String?
    private(set) var planRequest = 0
    private var settledRequest = 0
    private(set) var showingResumePrompt = false
    @ObservationIgnored private var pendingRestore: (session: NavigationSession, inputs: TripInputs, savedAt: Date)?

    /// What the current session was planned from, so a failed replan puts back whichever input changed.
    @ObservationIgnored private var plannedInputs: TripInputs?
    // Core Location can deliver a cached sample after a retry. Wait for a sample newer than the request.
    @ObservationIgnored private var retryAfter: Date?
    @ObservationIgnored private var locationUnusable = false
    /// One loop only: an `AsyncStream` splits its elements between consumers, so everything reads from here.
    @ObservationIgnored private var locationLoop: Task<Void, Never>?
    @ObservationIgnored private var walkLog: FileHandle?

    init(launch: LaunchOptions = LaunchOptions()) throws {
        // `get()` returns the checked map or throws the loading error back to the app.
        let graph = try MapGraph.bundled().get()
        let search = try RouteSearch.build(graph).get()
        let resolver = EndpointResolver(graph: graph, search: search)
        self.graph = graph
        self.search = search
        self.resolver = resolver
        self.launch = launch
        let archive = try SessionArchive()
        self.archive = archive
        edgesByID = Dictionary(uniqueKeysWithValues: graph.edges.map { ($0.edgeID, $0) })
        doors = Dictionary(grouping: resolver.entrances(), by: \.buildingID).mapValues { $0.map { ($0.label, $0.entranceID) } }
        restoreUnfinishedSession()
    }

    // MARK: Derived state

    /// Derived, so the screen and the trip can't disagree. It depends on a destination rather than a session, because the
    /// first plan can fail and leave no session.
    var screen: Screen {
        guard inputs.destination != nil else { return startStatus == .unchosen ? .start : .home }
        return switch session?.state {
        case nil, .planned: .route
        case .arrived: .arrival
        case .ended: .home
        default: .navigate
        }
    }

    var isPlanning: Bool { settledRequest != planRequest }
    var canGo: Bool { !isPlanning && session?.state == .planned }
    var isOutdoors: Bool { session?.currentRouteLeg.mode == .outdoor }
    // Allow background updates only during outdoor guidance that uses live phone GPS.
    var needsBackgroundLocation: Bool {
        launch.fixedStart == nil && isOutdoors && session?.positioningRuns == true
    }

    /// True until the first accurate fix on the leg, and again if fixes stop. No new fix arrives to trigger an update, so
    /// the view asks once a second; otherwise a poor signal looks like a frozen app.
    func isWaitingForGPS(at now: Date) -> Bool {
        guard let session, isOutdoors else { return false }
        return session.state == .started || latestFix.map { now.timeIntervalSince($0.sampledAt) > LocationFix.maximumAge } ?? true
    }

    var hasLaterIndoorLeg: Bool {
        guard let session else { return false }
        let current = session.currentRouteLeg
        return session.activeRoute.legs.contains {
            $0.mode == .indoor && !$0.instructions.isEmpty && $0.instructions.lowerBound >= current.instructions.upperBound
        }
    }

    var hasLaterOutdoorLeg: Bool {
        guard let session else { return false }
        let current = session.currentRouteLeg
        return session.activeRoute.legs.contains {
            $0.mode == .outdoor && !$0.instructions.isEmpty && $0.instructions.lowerBound >= current.instructions.upperBound
        }
    }

    var routeEndsOutdoors: Bool { session?.activeRoute.legs.last?.mode == .outdoor }

    // Offer a room at the deadline even if GPS has sent no reading.
    func startStatus(at now: Date) -> StartStatus {
        startStatus == .finding && now >= findingDeadline ? .chooseRoom(nil) : startStatus
    }

    func notice(at now: Date) -> String? {
        now < noticeDeadline ? notice : nil
    }

    /// Tells the user what the app is waiting on when Route has no start yet. Nil once there is a start.
    func startPrompt(at now: Date) -> String? {
        guard inputs.start == nil else { return nil }
        switch startStatus(at: now) {
        case .finding, .chosen: return "Finding your location"
        case .unchosen: return "Choose a starting point"
        case .chooseRoom(let reason):
            if let reason { return reason }
            if case .building = inputs.destination { return UnresolvedReason.startingPointRequired.message }
            return "Choose a starting point"
        }
    }

    func isWheelchairAccessible(_ route: Route) -> Bool {
        route.path.halfEdges.allSatisfy { edgesByID[$0.edgeID]?.stepFree ?? true }
    }

    func buildingName(_ id: String) -> String {
        graph.directory.buildings.first { $0.buildingID == id }?.name ?? id
    }

    /// Public rooms and buildings with exterior doors only: `suggestions` also returns private rooms, and a building with
    /// no door would fail as a destination. A start from a building would be a start from a door, which is cut,
    /// so the start picker keeps rooms only and lists them all before anything is typed.
    func searchResults(for query: String, mode: SearchMode) -> [SearchSuggestion] {
        if mode != .destination, query.trimmingCharacters(in: .whitespaces).isEmpty {
            return graph.directory.rooms.filter { !$0.isPrivate }.map(SearchSuggestion.room)
        }
        let visible = resolver.suggestions(for: query, limit: .max).filter { suggestion in
            switch suggestion {
            case .room(let room): !room.isPrivate
            case .building(let building): mode == .destination && doors[building.buildingID] != nil
            case .entrance: false
            }
        }
        return Array(visible.prefix(mode == .destination ? 8 : 50))
    }

    // MARK: Trip inputs

    func pickDestination(_ suggestion: SearchSuggestion) {
        let place: TripPlace? = switch suggestion {
        case .room(let room): .room(room)
        case .building(let building): .building(id: building.buildingID, name: building.name)
        case .entrance: nil
        }
        guard let place, place != inputs.destination else { return }
        inputs.destination = place
        requestPlan()
    }

    func pickStart(_ room: Room) {
        guard case .resolved(let endpoint) = resolver.resolve(roomID: room.roomID) else {
            planMessage = UnresolvedReason.roomLocationUnavailable.message
            return
        }
        startStatus = .chosen
        inputs.start = TripStart(endpoint: endpoint, name: "Room \(room.number)")
        requestPlan()
    }

    /// A resolved GPS start stays fixed until this is chosen again, so the routes on screen don't change while someone
    /// reads them.
    // The first request can use a recent fix. A retry needs a reading taken after the request.
    func useCurrentLocation(now: Date = .now) {
        let isRetry = if case .chooseRoom = startStatus(at: now) { true } else { false }
        retryAfter = isRetry ? now : nil
        startStatus = .finding
        findingDeadline = now.addingTimeInterval(Self.findingTimeout)
        if !isRetry {
            if let fixedStart = launch.fixedStart {
                latestFix = LocationFix(point: fixedStart, accuracyM: 5, sampledAt: now)
            }
            if let fix = latestFix, (0...LocationFix.maximumAge).contains(now.timeIntervalSince(fix.sampledAt)) {
                updateLocationStart(from: fix)
                if startStatus == .chosen { return }
            } else if locationUnusable {
                startStatus = .chooseRoom(nil)
            }
        }
        inputs.start = nil
        session = nil
        options = []
        plannedInputs = nil
        requestPlan()
    }

    /// Back to "Where are you starting?", for someone who tapped indoors or outdoors by mistake.
    func chooseStartAgain() {
        inputs.start = nil
        startStatus = .unchosen
    }

    func setPreset(_ preset: Preset) {
        guard preset != inputs.preset else { return }
        inputs.preset = preset
        requestPlan()
    }

    /// Sets `stepFree` only, not `minWidthM`. Only offered before Go, because the session can't add the rule later.
    func setWheelchair(_ wheelchair: Bool) {
        guard wheelchair != inputs.wheelchair else { return }
        inputs.wheelchair = wheelchair
        requestPlan()
    }

    func backToHome() {
        inputs.destination = nil
        session = nil
        options = []
        plannedInputs = nil
        planMessage = nil
        message = nil
        settledRequest = planRequest
    }

    private func requestPlan() {
        planRequest += 1
        planMessage = nil
        message = nil
    }

    // MARK: Planning

    /// Runs from `.task(id: planRequest)`. Reverting after a failure doesn't bump the ID, so a rollback can't start a new plan.
    func plan() async {
        let request = planRequest
        guard settledRequest != request else { return }
        let requested = inputs
        guard let place = requested.destination, let start = requested.start else {
            settledRequest = request
            return
        }
        let constraints = Constraints(stepFree: requested.wheelchair)
        // The right door depends on the start and the wheelchair setting, so a building is resolved again on every plan.
        let resolution = switch place {
        case .room(let room): resolver.resolve(roomID: room.roomID)
        case .building(let id, _): resolver.resolve(buildingID: id, from: start.endpoint.endpoint, constraints: constraints)
        }
        let destination: ResolvedEndpoint
        switch resolution {
        case .resolved(let endpoint): destination = endpoint
        case .alreadyThere: return settlePlan(request, failure: "You're already here")
        case .unresolved(let reason): return settlePlan(request, failure: reason.appMessage)
        default: return settlePlan(request, failure: "We couldn't find that place on the map.")
        }
        let planned = await NavigationSession.planTrip(
            origin: start.endpoint, destination: destination, constraints: constraints,
            preference: Preference(preset: requested.preset), positioning: Self.positioning, search: search, now: .now)
        // A cancelled plan still returns a baseline-only result, which must not replace what is on screen.
        guard !Task.isCancelled, request == planRequest, session?.state ?? .planned == .planned else { return }
        switch planned {
        case .success(let trip):
            session = trip.session
            options = trip.options
            plannedInputs = requested
            settledRequest = request
            persistSession()
        case .failure(let failure):
            settlePlan(request, failure: failure.message)
        }
    }

    /// The previous session stays, and the message stays until the user's next change.
    private func settlePlan(_ request: Int, failure: String) {
        if session != nil, let plannedInputs { inputs = plannedInputs }
        planMessage = failure
        settledRequest = request
    }

    func selectOption(_ pathID: String) {
        perform { try $0.selectOption(pathID) }
    }

    // MARK: Guidance

    func go() {
        guard canGo, perform({ try $0.start() }) != nil else { return }
        // Indoors the start step is the room the user just said they're in, so its "I'm near" would ask them to confirm
        // it again. Outdoors GPS moves past it on the first good fix.
        if session?.currentInstruction.kind == .start, !isOutdoors { perform { try $0.advanceStep() } }
    }

    func advanceStep() {
        perform { try $0.advanceStep() }
    }

    func goInside() {
        perform { try $0.advanceLeg(to: .indoor) }
    }

    func goOutside() {
        perform { try $0.advanceLeg(to: .outdoor) }
    }

    func arrive() {
        perform { try $0.arrive(by: .userArrived) }
    }

    func undoArrival() {
        perform { try $0.undoArrival() }
    }

    func finishTrip() {
        guard perform({ try $0.finishArrival() }) != nil else { return }
        clearTrip()
    }

    func endTrip() {
        guard perform({ try $0.cancel() }) != nil else { return }
        clearTrip()
    }

    func continueSavedTrip() {
        showingResumePrompt = false
        guard var pendingRestore else { return }
        guard Date.now.timeIntervalSince(pendingRestore.savedAt) <= 2 * 60 * 60 else {
            try? archive.expire(&pendingRestore.session, inputs: pendingRestore.inputs,
                                mapPackageVersion: graph.packageVersion ?? graph.checksum)
            self.pendingRestore = nil
            return
        }
        applyRestore(pendingRestore.session, inputs: pendingRestore.inputs)
        self.pendingRestore = nil
    }

    func discardSavedTrip() {
        showingResumePrompt = false
        guard var pendingRestore else { return }
        try? archive.discard(&pendingRestore.session, inputs: pendingRestore.inputs,
                             mapPackageVersion: graph.packageVersion ?? graph.checksum)
        self.pendingRestore = nil
    }

    func persistGuidancePeriodically() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            if let session, [.started, .tracking, .deviated].contains(session.state) { persistSession() }
        }
    }

    func persistForSuspension() { persistSession() }

    func clearMessage() {
        message = nil
    }

    private func clearTrip() {
        inputs = TripInputs()
        session = nil
        options = []
        plannedInputs = nil
        notice = nil
        message = nil
        planMessage = nil
        settledRequest = planRequest
        // The next trip can start somewhere else, so it asks indoors or outdoors again.
        startStatus = .unchosen
    }

    private func restoreUnfinishedSession() {
        guard let (savedSessionValue, savedInputs, savedAt, savedMapVersion) = try? archive.unfinished() else { return }
        var savedSession = savedSessionValue
        let age = Date.now.timeIntervalSince(savedAt)
        guard age <= 2 * 60 * 60 else {
            try? archive.expire(&savedSession, inputs: savedInputs, mapPackageVersion: savedMapVersion)
            return
        }
        if savedMapVersion != (graph.packageVersion ?? graph.checksum) {
            try? archive.remove(savedSession.id)
            var replannedInputs = savedInputs
            if let start = savedInputs.start {
                let refreshedStart: ResolvedEndpoint
                if let room = start.endpoint.room, case .resolved(let resolved) = resolver.resolve(roomID: room.roomID) {
                    refreshedStart = resolved
                } else {
                    let point = savedSession.activeRoute.path.originPoint
                    let rules = Constraints(stepFree: savedInputs.wheelchair)
                    let result = resolver.resolve(reroutePoint: point, constraints: rules)
                    refreshedStart = if case .resolved(let resolved) = result { resolved } else { start.endpoint }
                }
                replannedInputs.start = TripStart(endpoint: refreshedStart, name: start.name)
            }
            inputs = replannedInputs
            plannedInputs = replannedInputs
            planRequest += 1
            return
        }
        if age <= 2 * 60 {
            applyRestore(savedSession, inputs: savedInputs)
        } else {
            pendingRestore = (savedSession, savedInputs, savedAt)
            showingResumePrompt = true
        }
    }

    private func applyRestore(_ restored: NavigationSession, inputs restoredInputs: TripInputs) {
        inputs = restoredInputs
        session = restored
        options = restored.options.map { NavigationSession.RankedRoute(route: $0, explanation: nil) }
        plannedInputs = restoredInputs
        settledRequest = planRequest
        persistSession()
    }

    private func persistSession() {
        guard let session else { return }
        try? archive.save(session, inputs: inputs, mapPackageVersion: graph.packageVersion ?? graph.checksum)
    }

    /// `NavigationSession` is a struct with mutating methods, so every action goes through this one copy. A throw means
    /// nothing changed.
    @discardableResult
    private func perform<Value>(_ action: (inout NavigationSession) throws -> Value) -> Value? {
        message = nil
        guard var current = session else { return nil }
        switch Result(catching: { try action(&current) }) {
        case .success(let value):
            session = current
            keepLegInStep()
            persistSession()
            return value
        case .failure:
            message = TripMessage(text: Self.failedCall)
            return nil
        }
    }

    /// A route whose first step is a door leaves `session.leg` outdoor while the step is indoor. The screen would show
    /// tap mode, `advanceStep()` would throw and GPS couldn't move the step either.
    private func keepLegInStep() {
        guard var current = session, [.started, .tracking, .deviated].contains(current.state) else { return }
        let stepIsOutdoor = current.currentRouteLeg.mode == .outdoor
        let legIsOutdoor = if case .outdoor = current.leg { true } else { false }
        guard stepIsOutdoor != legIsOutdoor,
              (try? current.followRouteLeg(to: stepIsOutdoor ? .outdoor : .indoor)) != nil else { return }
        session = current
    }

    // MARK: Recovery

    /// Indoors there is no fix to use. Outdoors `currentStepOrigin` can be up to 125 m behind the user, so it is the fallback.
    func reportBlocked(_ step: RouteInstruction) {
        guard let session else { return }
        let origin: ResolvedEndpoint = if isOutdoors, let fix = freshFix,
            case .resolved(let endpoint) = resolver.resolve(reroutePoint: fix.point, constraints: session.constraints) {
            endpoint
        } else {
            session.currentStepOrigin
        }
        let edges = session.activeRoute.edgeIDs(of: step)
        reroute { [search] in try $0.reportUnavailable(.edges(edges), origin: origin, now: .now, search: search) }
    }

    /// Returns true when the fix is inside a building, so the caller opens "I'm somewhere else".
    @discardableResult
    func rerouteFromHere() -> Bool {
        guard let session, let fix = freshFix, fix.isAccurate else {
            message = TripMessage(text: "Waiting for GPS. Try again in a moment.")
            return false
        }
        switch resolver.resolve(reroutePoint: fix.point, constraints: session.constraints) {
        case .resolved(let origin):
            reroute { [search] in try $0.rerouteFromHere(origin: origin, now: .now, search: search) }
        case .selectRoom:
            return true
        case .unresolved(let reason):
            message = TripMessage(text: reason.appMessage)
        default:
            message = TripMessage(text: Self.failedCall)
        }
        return false
    }

    func rerouteFromRoom(_ room: Room) {
        guard case .resolved(let origin) = resolver.resolve(roomID: room.roomID) else {
            message = TripMessage(text: UnresolvedReason.roomLocationUnavailable.message)
            return
        }
        reroute { [search] in try $0.rerouteFromHere(origin: origin, now: .now, search: search) }
    }

    func rerouteFromDoor(_ entranceID: String) {
        reroute { [search] in try $0.rerouteFromDoor(entranceID: entranceID, now: .now, search: search) }
    }

    private func reroute(_ call: (inout NavigationSession) throws -> NavigationSession.RerouteResult) {
        guard let result = perform(call) else { return }
        presentReroute(result)
    }

    private func presentReroute(_ result: NavigationSession.RerouteResult) {
        switch result {
        case .switched:
            showNotice("\(result.message) \((session?.lastRerouteChangeMS ?? 0).changeText)")
            // A recorded walk only matches its original route.
        case .keptRoute(.noRoute), .keptRoute(.noKnownOrigin), .keptRoute(.unresolvedEndpoint):
            message = TripMessage(text: result.message, action: .chooseLocation)
        case .atDestination:
            message = TripMessage(text: result.message, action: .arrive)
        default:
            message = TripMessage(text: result.message)
        }
    }

    private func showNotice(_ text: String) {
        notice = text
        noticeDeadline = .now.addingTimeInterval(Self.noticeDuration)
    }

    // MARK: Location

    /// Runs for the life of the app, because Home needs GPS before Go, and an undo needs it after arrival to re-arm
    /// outdoor arrival. The session itself still ignores positions until Go.
    func beginLocating() {
        if launch.logsWalk { openWalkLog() }
        guard launch.fixedStart != nil else { return consume(.live()) }
        latestFix = fixedStartFix
    }

    private var fixedStartFix: LocationFix? {
        launch.fixedStart.map { LocationFix(point: $0, accuracyM: 5, sampledAt: .now) }
    }

    private var freshFix: LocationFix? {
        latestFix.flatMap { (0...LocationFix.maximumAge).contains(Date.now.timeIntervalSince($0.sampledAt)) ? $0 : nil }
    }

    private func consume(_ feed: AsyncStream<LocationReading>) {
        locationLoop?.cancel()
        locationLoop = Task {
            for await reading in feed {
                acceptReading(reading)
            }
        }
    }

    // An unusable reading clears the saved fix and interrupts the deviation check.
    func acceptReading(_ reading: LocationReading, now: Date = .now) {
        switch reading {
        case .fix(let fix):
            locationUnusable = false
            accept(fix, now: now)
        case .unusable:
            locationUnusable = true
            // A recently cached fix stops being usable as soon as the location feed says so.
            latestFix = nil
            if startStatus == .finding { startStatus = .chooseRoom(nil) }
            updateOutdoorGuidance(from: nil, now: now)
        }
    }

    func accept(_ fix: LocationFix, now: Date = .now) {
        logFix(fix)
        let isFresh = (0...LocationFix.maximumAge).contains(now.timeIntervalSince(fix.sampledAt))
        if isFresh { latestFix = fix }

        // A fix arriving after the deadline cannot take over a start already offered as a classroom choice.
        if startStatus == .finding {
            if now >= findingDeadline {
                startStatus = .chooseRoom(nil)
            } else if retryAfter.map({ fix.sampledAt > $0 }) ?? true {
                if isFresh {
                    updateLocationStart(from: fix)
                } else {
                    startStatus = .chooseRoom(nil)
                }
            }
        }
        updateOutdoorGuidance(from: fix, now: now)
    }

    // Update a copy of the trip and save it so the screen can show the new step or route.
    private func updateOutdoorGuidance(from fix: LocationFix?, now: Date) {
        guard var current = session, [.started, .tracking, .deviated].contains(current.state) else { return }
        do {
            let result = try current.receive(fix, receivedAt: now, resolver: resolver)
            session = current
            keepLegInStep()
            persistSession()
            if let result { presentReroute(result) }
            if let fix, let session, isOutdoors { suggestDifferentDoor(near: fix, session: session) }
        } catch {
            message = TripMessage(text: Self.failedCall)
        }
    }

    private func suggestDifferentDoor(near fix: LocationFix, session: NavigationSession) {
        guard message == nil, fix.isAccurate, session.currentRouteLeg.mode == .outdoor,
              let buildingID = session.destination.room?.buildingID ?? session.destination.endpoint.building,
              let selected = selectedEntranceID(in: session),
              resolver.nearbyEntrance(to: fix.point, in: buildingID, excluding: selected, within: 12) != nil else { return }
        message = TripMessage(text: "Did you go in a different door?", action: .chooseDoor)
    }

    private func selectedEntranceID(in session: NavigationSession) -> String? {
        let current = session.currentRouteLeg
        guard let indoor = session.activeRoute.legs.first(where: {
            $0.mode == .indoor && !$0.instructions.isEmpty && $0.instructions.lowerBound >= current.instructions.upperBound
        }) else { return nil }
        return indoor.edgeOccurrences.lazy.compactMap { occurrence in
            let half = session.activeRoute.path.halfEdges[occurrence]
            return self.edgesByID[half.edgeID].flatMap { $0.transitionType == .entrance ? $0.refID : nil }
        }.first
    }

    // Save a usable GPS start for planning. Otherwise, offer room selection.
    private func updateLocationStart(from fix: LocationFix) {
        switch resolver.resolve(fix: fix, constraints: Constraints(stepFree: inputs.wheelchair)) {
        case .resolved(let endpoint):
            startStatus = .chosen
            inputs.start = TripStart(endpoint: endpoint, name: "Current location")
            requestPlan()
        case .unresolved(.inaccurateFix):
            startStatus = .chooseRoom("Your location isn't accurate enough. Choose a room.")
        case .unresolved(let reason):
            startStatus = .chooseRoom(reason.appMessage)
        default:
            startStatus = .chooseRoom(nil)
        }
    }

    // MARK: Walk files

    private static var documents: URL { URL.documentsDirectory }

    /// One JSON line per fix, written straight away, so a crash doesn't lose the walk.
    private func openWalkLog() {
        let url = Self.documents.appending(path: "walk-\(Int(Date.now.timeIntervalSince1970)).jsonl")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        walkLog = try? FileHandle(forWritingTo: url)
    }

    private func logFix(_ fix: LocationFix) {
        guard let walkLog, let line = try? JSONEncoder().encode(fix) else { return }
        try? walkLog.write(contentsOf: line + Data("\n".utf8))
    }
}

extension UnresolvedReason {
    /// The backend's text, except where it offers a spot on the map, which the app has no way to pick.
    var appMessage: String {
        switch self {
        case .noOutdoorPathNearby: "You're too far from a mapped path. Choose a room."
        case .invalidCoordinates: "We couldn't read that location. Choose a room."
        default: message
        }
    }
}

/// The formats section 4 of the proposal fixes for each place a time or count appears. Times are in milliseconds.
extension Int {
    var clockText: String {
        let seconds = self / 1000
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }

    var timeLeftText: String {
        self < 60_000 ? "Under 1 min" : "\(Int((Double(self) / 60_000).rounded())) min"
    }

    var changeText: String {
        guard abs(self) >= 30_000 else { return "About the same time" }
        return "\(self > 0 ? "+" : "-")\(Int((Double(abs(self)) / 60_000).rounded())) min"
    }

    /// Counts steps after the current one, including arrive. It reads naturally after a reroute, where "Step 14 of 20"
    /// would jump to "Step 2 of 9".
    var stepsLeftText: String {
        switch self - 1 {
        case ...0: "last step"
        case 1: "1 step left"
        case let count: "\(count) steps left"
        }
    }
}
