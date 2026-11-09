import CoreLocation
import Foundation
import MapStore
import Observation
import RouteFinder

/// How this launch gets its positions. Launch arguments are lost on a home-screen relaunch, which returns the app to
/// live GPS, so replay clips must be started from Xcode.
struct LaunchOptions {
    var fixedStart: MapPoint?
    var walkName: String?
    var logsWalk = false
    var replaySpeed = 1.0

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        // Xcode passes a scheme argument with spaces as separate words only sometimes, so both spellings work.
        let words = arguments.flatMap { $0.split(separator: " ").map(String.init) }
        func value(after flag: String) -> String? {
            words.firstIndex(of: flag).flatMap { words.indices.contains($0 + 1) ? words[$0 + 1] : nil }
        }
        let coordinates = value(after: "--start")?.split(separator: ",").compactMap { Double($0) } ?? []
        fixedStart = coordinates.count == 2 ? MapPoint(x: coordinates[0], y: coordinates[1]) : nil
        walkName = value(after: "--walk")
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

enum TripPlace: Hashable {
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

struct TripStart: Equatable {
    let endpoint: ResolvedEndpoint
    let name: String
}

struct TripInputs: Equatable {
    var start: TripStart?
    var destination: TripPlace?
    var preset = Preset.fastest
    var wheelchair = false
}

struct TripMessage: Equatable {
    enum Action {
        case chooseLocation, arrive
    }

    let text: String
    var action: Action?
}

enum SearchMode: String, Identifiable {
    /// `indoorStart` is the start picker without "Current location", for someone who said they're inside.
    case destination, start, indoorStart
    var id: String { rawValue }
}

@MainActor @Observable
final class TripModel {
    /// Listed rather than read from `Preset.allCases`, which also holds Avoid Bus.
    static let presets: [(preset: Preset, title: String)] = [(.fastest, "Fastest"), (.balanced, "Balanced"), (.stayIndoors, "Stay Indoors")]
    private static let positioning = NavigationSession.Positioning(outdoor: true, indoor: false)
    private static let freshFixAge: TimeInterval = 10
    private static let failedCall = "That didn't work. Try again."

    @ObservationIgnored let graph: MapGraph
    @ObservationIgnored let search: RouteSearch
    @ObservationIgnored let resolver: EndpointResolver
    @ObservationIgnored let edgesByID: [Int: MapStore.Edge]
    /// The four GGBL doors, named as `suggestions` names them. The IDs are never shown.
    @ObservationIgnored let doors: [(label: String, entranceID: String)]
    @ObservationIgnored private let launch: LaunchOptions

    private(set) var inputs = TripInputs()
    private(set) var options: [NavigationSession.RankedRoute] = []
    private(set) var session: NavigationSession?
    private(set) var latestFix: LocationFix?
    private(set) var startStatus = StartStatus.unchosen
    private(set) var notice: String?
    private(set) var message: TripMessage?
    private(set) var planMessage: String?
    private(set) var planRequest = 0
    private var settledRequest = 0

    /// What the current session was planned from, so a failed replan puts back whichever input changed.
    @ObservationIgnored private var plannedInputs: TripInputs?
    @ObservationIgnored private var awaitsLocationStart = false
    @ObservationIgnored private var startTimer: Task<Void, Never>?
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?
    /// One loop only: an `AsyncStream` splits its elements between consumers, so everything reads from here.
    @ObservationIgnored private var locationLoop: Task<Void, Never>?
    @ObservationIgnored private var recordedWalk: [LocationFix]?
    @ObservationIgnored private var walkLog: FileHandle?

    init(launch: LaunchOptions = LaunchOptions()) throws {
        let graph = try BundledMap.load().get()
        let search = try RouteSearch.build(graph).get()
        let resolver = EndpointResolver(graph: graph, search: search)
        self.graph = graph
        self.search = search
        self.resolver = resolver
        self.launch = launch
        edgesByID = Dictionary(uniqueKeysWithValues: graph.edges.map { ($0.edgeID, $0) })
        let nodesByID = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.nodeID, $0) })
        doors = resolver.suggestions(for: "GG Brown", includingEntrances: true, limit: .max).compactMap { suggestion in
            guard case .entrance(let label, let endpoint) = suggestion, case .nodes(let starts, _) = endpoint.endpoint.place,
                  let entranceID = starts.first.flatMap({ nodesByID[$0]?.refID }) else { return nil }
            return (label, entranceID)
        }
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

    /// True until the first accurate fix on the leg, and again if fixes stop. No new fix arrives to trigger an update, so
    /// the view asks once a second; otherwise a poor signal looks like a frozen app.
    func isWaitingForGPS(at now: Date) -> Bool {
        guard let session, isOutdoors else { return false }
        return session.state == .started || latestFix.map { now.timeIntervalSince($0.sampledAt) > Self.freshFixAge } ?? true
    }

    var hasLaterIndoorLeg: Bool {
        guard let session else { return false }
        let current = session.currentRouteLeg
        return session.activeRoute.legs.contains {
            $0.mode == .indoor && !$0.instructions.isEmpty && $0.instructions.lowerBound >= current.instructions.upperBound
        }
    }

    var routeEndsOutdoors: Bool { session?.activeRoute.legs.last?.mode == .outdoor }

    /// Tells the user what the app is waiting on when Route has no start yet. Nil once there is a start.
    var startPrompt: String? {
        guard inputs.start == nil else { return nil }
        switch startStatus {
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

    /// Public rooms and GG Brown only: `suggestions` also returns Dow, whose building destination fails because it has
    /// no exterior doors, and all 14 private rooms. A start from a building would be a start from a door, which is cut,
    /// so the start picker keeps rooms only and lists them all before anything is typed.
    func searchResults(for query: String, mode: SearchMode) -> [SearchSuggestion] {
        if mode != .destination, query.trimmingCharacters(in: .whitespaces).isEmpty {
            return graph.directory.rooms.filter { !$0.isPrivate }.map(SearchSuggestion.room)
        }
        let visible = resolver.suggestions(for: query, limit: .max).filter { suggestion in
            switch suggestion {
            case .room(let room): !room.isPrivate
            case .building(let building): mode == .destination && building.buildingID == "GGBL"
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
        stopWaitingForLocationStart()
        startStatus = .chosen
        inputs.start = TripStart(endpoint: endpoint, name: "Room \(room.number)")
        requestPlan()
    }

    /// A resolved GPS start stays fixed until this is chosen again, so the routes on screen don't change while someone
    /// reads them.
    func useCurrentLocation() {
        awaitsLocationStart = true
        startStatus = .finding
        if launch.fixedStart != nil { latestFix = fixedStartFix }
        if let fix = freshFix { updateLocationStart(from: fix) }
        guard awaitsLocationStart else { return }
        inputs.start = nil
        session = nil
        options = []
        plannedInputs = nil
        requestPlan()
        if launch.fixedStart == nil { armStartTimer() }
    }

    /// Back to "Where are you starting?", for someone who tapped indoors or outdoors by mistake.
    func chooseStartAgain() {
        stopWaitingForLocationStart()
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
        guard canGo, perform({ try $0.start() }) != nil, let route = session?.activeRoute else { return }
        // Indoors the start step is the room the user just said they're in, so its "I'm near" would ask them to confirm
        // it again. Outdoors GPS moves past it on the first good fix.
        if session?.currentInstruction.kind == .start, !isOutdoors { perform { try $0.advanceStep() } }
        guard launch.fixedStart != nil else { return }
        playWalk(recordedWalk ?? LocationFeed.simulatedWalk(along: route))
    }

    func advanceStep() {
        perform { try $0.advanceStep() }
    }

    func goInside() {
        perform { try $0.advanceLeg(to: .indoor) }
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

    func clearMessage() {
        message = nil
    }

    private func clearTrip() {
        if launch.fixedStart != nil { locationLoop?.cancel() }
        noticeTimer?.cancel()
        inputs = TripInputs()
        session = nil
        options = []
        plannedInputs = nil
        notice = nil
        message = nil
        planMessage = nil
        settledRequest = planRequest
        // The next trip can start somewhere else, so it asks indoors or outdoors again.
        stopWaitingForLocationStart()
        startStatus = .unchosen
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
        guard stepIsOutdoor != legIsOutdoor, (try? current.advanceLeg(to: stepIsOutdoor ? .outdoor : .indoor)) != nil else { return }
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
        switch result {
        case .switched(let route):
            showNotice("\(result.message) \(TripFormat.change(session?.lastRerouteChangeMS ?? 0))")
            // A recorded walk only matches its original route.
            if launch.fixedStart != nil { playWalk(LocationFeed.simulatedWalk(along: route)) }
        case .keptRoute(.noRoute), .keptRoute(.noKnownOrigin), .keptRoute(.unresolvedEndpoint):
            message = TripMessage(text: result.message, action: .chooseLocation)
        case .atDestination:
            message = TripMessage(text: result.message, action: .arrive)
        default:
            message = TripMessage(text: result.message)
        }
    }

    private func showNotice(_ text: String) {
        noticeTimer?.cancel()
        notice = text
        noticeTimer = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }

    // MARK: Location

    /// Runs for the life of the app, because Home needs GPS before Go, and an undo needs it after arrival to re-arm
    /// outdoor arrival. The session itself still ignores positions until Go.
    func beginLocating() {
        if launch.logsWalk { openWalkLog() }
        guard launch.fixedStart != nil else { return consume(LocationFeed.live()) }
        if let name = launch.walkName { recordedWalk = Self.readWalk(named: name) }
        latestFix = fixedStartFix
    }

    private var fixedStartFix: LocationFix? {
        launch.fixedStart.map { LocationFix(point: $0, accuracyM: 5, sampledAt: .now) }
    }

    private var freshFix: LocationFix? {
        latestFix.flatMap { Date.now.timeIntervalSince($0.sampledAt) <= Self.freshFixAge ? $0 : nil }
    }

    private func playWalk(_ walk: [LocationFix]) {
        consume(LocationFeed.replay(walk, speed: launch.replaySpeed))
    }

    private func consume(_ feed: AsyncStream<LocationFix>) {
        locationLoop?.cancel()
        locationLoop = Task {
            for await fix in feed { accept(fix) }
        }
    }

    /// The age check sits here so it covers Navigate as well as Home: one 10-minute-old fix near the door would otherwise
    /// jump a trip to step 9, and steps can't go back.
    func accept(_ fix: LocationFix, now: Date = .now) {
        logFix(fix)
        guard now.timeIntervalSince(fix.sampledAt) <= Self.freshFixAge else { return }
        latestFix = fix
        if awaitsLocationStart { updateLocationStart(from: fix) }
        guard var current = session, current.positioningRuns,
              (try? current.receive(fix, receivedAt: now)) != nil else { return }
        session = current
        keepLegInStep()
    }

    private func updateLocationStart(from fix: LocationFix) {
        switch resolver.resolve(fix: fix, constraints: Constraints(stepFree: inputs.wheelchair)) {
        case .resolved(let endpoint):
            stopWaitingForLocationStart()
            startStatus = .chosen
            inputs.start = TripStart(endpoint: endpoint, name: "Current location")
            // Also covers someone who picked a room before GPS resolved.
            requestPlan()
        case .unresolved(.inaccurateFix): break
        case .unresolved(let reason): startStatus = .chooseRoom(reason.appMessage)
        default: startStatus = .chooseRoom(nil)
        }
    }

    private func stopWaitingForLocationStart() {
        awaitsLocationStart = false
        startTimer?.cancel()
    }

    /// `LocationFeed.live()` stays silent on no signal and hides the permission answer, so both are read here. Denied or
    /// approximate location can never produce a usable fix, so those go to "Choose a room" at once.
    private func armStartTimer() {
        startTimer?.cancel()
        startTimer = Task {
            let manager = CLLocationManager()
            while manager.authorizationStatus == .notDetermined, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
            }
            let usable = [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus)
                && manager.accuracyAuthorization == .fullAccuracy
            if usable { try? await Task.sleep(for: .seconds(10)) }
            guard !Task.isCancelled, startStatus == .finding else { return }
            startStatus = .chooseRoom(nil)
        }
    }

    // MARK: Walk files

    private static var documents: URL { URL.documentsDirectory }

    private static func readWalk(named name: String) -> [LocationFix]? {
        guard let text = try? String(contentsOf: documents.appending(path: "\(name).jsonl"), encoding: .utf8) else { return nil }
        let walk = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(LocationFix.self, from: Data($0.utf8)) }
        return walk.isEmpty ? nil : walk
    }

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

/// The formats section 4 of the proposal fixes for each place a time or count appears.
enum TripFormat {
    static func clock(_ ms: Int) -> String {
        let seconds = ms / 1000
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }

    static func timeLeft(_ ms: Int) -> String {
        ms < 60_000 ? "Under 1 min" : "\(Int((Double(ms) / 60_000).rounded())) min"
    }

    static func change(_ ms: Int) -> String {
        guard abs(ms) >= 30_000 else { return "About the same time" }
        return "\(ms > 0 ? "+" : "-")\(Int((Double(abs(ms)) / 60_000).rounded())) min"
    }

    /// Counts steps after the current one, including arrive. It reads naturally after a reroute, where "Step 14 of 20"
    /// would jump to "Step 2 of 9".
    static func stepsLeft(_ remainingInstructions: Int) -> String {
        switch remainingInstructions - 1 {
        case ...0: "last step"
        case 1: "1 step left"
        case let count: "\(count) steps left"
        }
    }
}
