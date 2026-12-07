import Foundation
import MapStore

/// The navigation lifecycle, isolated from UI and platform location APIs. The only module that can ask for a reroute.
/// Each reroute runs request, search and install in one synchronous mutating call, so an immediate switch needs no
/// waiting state; `rerouting` is logged but nothing outside the call can observe it. Time is passed in as `now`, so the
/// 10 s and 60 s rules can be tested without a clock.
public struct NavigationSession: Sendable, Codable {
    public enum State: String, Sendable, CaseIterable, Codable {
        case planned, started, tracking, deviated, rerouting, paused, arrived, ended
    }

    public enum Leg: Sendable, Equatable, Codable {
        case outdoor(positioningEnabled: Bool)
        case indoor(positioningEnabled: Bool)
    }

    /// What `advanceLeg` accepts, so a caller can't contradict the session's positioning flags.
    public enum LegKind: Sendable {
        case outdoor, indoor
    }

    /// Outdoor is false in the skeletal product and true with NAV-3; indoor is false until Stretch Goal 2.
    public struct Positioning: Sendable, Equatable, Codable {
        public let outdoor: Bool
        public let indoor: Bool

        public init(outdoor: Bool, indoor: Bool) {
            self.outdoor = outdoor
            self.indoor = indoor
        }
    }

    public enum IndoorPositioningMode: Sendable, Codable {
        case manual, suggest, automatic
    }

    public struct ArrivalResult: Sendable, Equatable, Codable {
        public let sessionID: UUID
        public let destination: ResolvedEndpoint
    }

    public enum Trigger: String, Sendable, Codable {
        case plan, selectOption, go, gpsAccurate, indoorPositionConfident
        case stepAdvanced, legEnded, offRouteConfirmed, backOnRoute, rerouteRequested
        case rerouteSucceeded, rerouteFailed, rerouteDestinationReached, unavailableReported, constraintRelaxed
        case entranceReached, exitReached, userInside, userOutside
        case timedOut = "timed_out"
        case appSuspended, resumed, arrivalRule, userArrived, arrivalUndone, arrivalScreenDismissed, cancelled
    }

    public struct Event: Sendable, Equatable, Codable {
        public let from: State
        public let to: State
        public let trigger: Trigger
    }

    /// A throw means the caller made a mistake and nothing changed; a `RerouteResult` means the trip reached an
    /// outcome, even a failed one.
    public enum SessionError: Error, Equatable {
        case invalidTransition(State, State)
        case invalidOperation
        case unknownOption
        case inaccurateFix
        case unknownElement
        case emptyReport
        case notAnEntrance
        case exitOnlyEntrance
        case constraintNotSet
        case notAnOutdoorOrigin
    }

    /// An option as the options screen shows it. `RankedResult` names routes by ID only.
    public struct RankedRoute: Sendable, Equatable {
        public let route: Route
        public let explanation: String?

        public init(route: Route, explanation: String?) {
            self.route = route
            self.explanation = explanation
        }
    }

    /// Everything the options screen needs. `options` is in ranked order and the first is already selected.
    public struct PlannedTrip: Sendable {
        public var session: NavigationSession
        public let options: [RankedRoute]
        public let ranking: RankedResult
    }

    public struct PreviewRanking: Sendable {
        fileprivate let ranking: RankedResult
        fileprivate let paths: [RoutePath]
        fileprivate let baselineLabels: [SearchLabel]
    }

    /// `Outcome` isn't an `Error`, so `plan` wraps whatever `baselineRoute` answered.
    public struct PlanFailure: Error, Equatable {
        public let outcome: Outcome

        public var message: String {
            switch outcome {
            case .noRouteUnderConstraints: "No route from here fits your accessibility settings."
            case .privateAccessOnly: "That place can only be reached through private areas."
            case .blockedByExclusions: "Every way there passes something reported blocked."
            case .unresolvedEndpoint: "We couldn't find that place on the map."
            case .samePlace, .destinationReached: "You're already there."
            case .noRoute, .path: "No route found between these places."
            }
        }
    }

    public enum RerouteFailure: Sendable, Hashable, Codable {
        case noRouteUnderConstraints([Relaxation])
        case noRoute
        case privateAccessOnly
        case unresolvedEndpoint
        case blockedByExclusions
        case noKnownOrigin
    }

    public enum RerouteResult: Sendable, Hashable {
        case switched(Route)
        case atDestination
        case suppressed
        case recorded
        case keptRoute(RerouteFailure)

        /// What to tell the user. A switch adds the session's `lastRerouteChangeMS`, and a walk out of a blocked span
        /// says so rather than presenting itself as an ordinary route.
        public var message: String {
            switch self {
            case .switched(let route) where route.usesExcludedEdges: "Head back the way you came, then follow the new route."
            case .switched: "Route updated."
            case .atDestination: "You're already at your destination."
            case .suppressed: "Your route was just updated. Try again in a moment."
            case .recorded: "Thanks. We'll avoid that for the rest of this trip."
            case .keptRoute(.noRouteUnderConstraints): "No route from here fits your accessibility settings. Keeping your current route."
            case .keptRoute(.noRoute): "No route found from here. Keeping your current route."
            case .keptRoute(.privateAccessOnly): "That place can only be reached through private areas. Keeping your current route."
            case .keptRoute(.unresolvedEndpoint): "We couldn't find that place on the map. Choose where you are."
            case .keptRoute(.blockedByExclusions): "Every way from here passes something you reported blocked. Keeping your current route."
            case .keptRoute(.noKnownOrigin): "We don't know where you are. Choose your location to reroute."
            }
        }
    }

    /// Edges, as "Passage blocked" names them, or a vertical link, connector or entrance by its reference ID.
    public enum UnavailableReport: Sendable, Hashable {
        case edges([Int])
        case reference(String)
    }

    static let holdDuration: TimeInterval = 60
    static let rerouteInterval: TimeInterval = 10

    public let id: UUID
    /// Retains the IOPE-1 request; coordinate requests can differ from the routed endpoint. Both stay fixed for the trip,
    /// except when a selected entrance is reported blocked and another door takes over.
    public private(set) var destination: ResolvedEndpoint
    public private(set) var destinationPoint: MapPoint
    public var indoorPositioningMode: IndoorPositioningMode
    public private(set) var arrivalResult: ArrivalResult?
    private var arrivalStartedAt: TimeInterval?
    private var lastGPSAt: TimeInterval?
    private var deviationStartedAt: Date?
    private var lastOutdoorSampleAt: Date?
    private var doorStopStartedAt: Date?
    private var doorStopSampleAt: Date?
    private var doorStopPoint: MapPoint?
    private var outsideStartedAt: Date?
    private var outsideSampleAt: Date?
    // Bad fixes can break the countdown, but only a confirmed return can rearm an attempted reroute.
    private var attemptedDeviationReroute = false
    /// After an undone arrival, someone still standing at the point isn't arriving again until they've left it.
    private var arrivalAwaitsDeparture = false
    public private(set) var state: State = .planned
    public private(set) var leg: Leg
    /// Exclusions accumulate here and last the trip; only a successful `relaxConstraint` drops anything.
    public private(set) var constraints: Constraints
    public private(set) var activeRoute: Route
    public private(set) var routeHistory: [Route]
    /// The baseline first; it is never discarded and stays selectable.
    public private(set) var options: [Route]
    /// Effective labels by `pathID`, because a route record never changes and a late result can still add labels.
    public private(set) var optionLabels: [String: [SearchLabel]]
    /// Stays set after a reroute replaces the active route. A reroute can fall back to `standard`, so reading the
    /// active route's labels would lose the user's choice after one fallback.
    public private(set) var selectedPathID: String
    /// Into `activeRoute.instructions`, across every leg.
    public private(set) var stepIndex = 0
    public private(set) var events: [Event] = []
    /// A date rather than a flag, because a flag can't expire.
    public private(set) var holdUntil: Date?
    public private(set) var lastRerouteFailure: RerouteFailure?
    /// Keeps a known-blocked route visible and retried after its hold ends.
    public private(set) var activeRouteBlocked = false
    public private(set) var lastRerouteAt: Date?
    /// New route time minus what was left of the old one, for the "+N min" notice, which progress can't say once reset.
    public private(set) var lastRerouteChangeMS: Int?
    /// Direction of travel by edge ID, for walking out of a blocked span. The first recorded direction stays, because
    /// re-reporting while walking out would otherwise flip it and block the way out.
    public private(set) var spanTravel: [Int: Bool] = [:]
    private let positioning: Positioning
    private var pausedState: State?

    /// Exclusions passed in are ignored, so nothing can carry over from an earlier trip. Starts no sensors. The arrival
    /// point comes from the planned route without snapping again, and stays fixed through option changes and rerouting.
    public static func plan(origin: ResolvedEndpoint, destination: ResolvedEndpoint, constraints: Constraints,
                            positioning: Positioning, search: RouteSearch, now: Date,
                            indoorPositioningMode: IndoorPositioningMode = .manual) -> Result<NavigationSession, PlanFailure> {
        let hardRules = Constraints(stepFree: constraints.stepFree, minWidthM: constraints.minWidthM)
        let outcome = search.baselineRoute(from: origin.endpoint, to: destination.endpoint, constraints: hardRules)
        guard case .path(let path) = outcome else { return .failure(PlanFailure(outcome: outcome)) }
        let id = UUID()
        let baseline = search.makeRoute(path, tripID: id, role: .baseline, origin: origin.endpoint,
                                      destination: destination.room, now: now)
        return .success(NavigationSession(id: id, destination: destination, constraints: hardRules,
                                          positioning: positioning, baseline: baseline,
                                          indoorPositioningMode: indoorPositioningMode))
    }

    /// From a request to a session with ranked options, searching once. A baseline drops the all-indoor label unless the
    /// user asked for Stay Indoors: ranking searches all-indoor on every run, and a label from that would make later
    /// reroutes keep indoors for someone who never asked.
    public static func planTrip(origin: ResolvedEndpoint, destination: ResolvedEndpoint, constraints: Constraints,
                                preference: Preference?, weather: WeatherContext? = nil, positioning: Positioning,
                                search: RouteSearch, now: Date,
                                indoorPositioningMode: IndoorPositioningMode = .manual) async -> Result<PlannedTrip, PlanFailure> {
        switch plan(origin: origin, destination: destination, constraints: constraints, positioning: positioning,
                    search: search, now: now, indoorPositioningMode: indoorPositioningMode) {
        case .failure(let failure): return .failure(failure)
        case .success(var session):
            let preview = await session.rankPreview(preference: preference, weather: weather, search: search)
            let options = session.applyPreview(preview, search: search, now: now)
            return .success(PlannedTrip(session: session, options: options, ranking: preview.ranking))
        }
    }

    /// Ranks the existing baseline so preview options can arrive after the baseline is ready to use.
    public func rankPreview(preference: Preference?, weather: WeatherContext?, search: RouteSearch) async -> PreviewRanking {
        let baseline = options[0]
        let (ranking, found) = await RankedResult.rankedAlternatives(
            tripId: id.uuidString, search: search, origin: baseline.origin, destination: destination.endpoint,
            constraints: constraints, baseline: baseline.path, preference: preference, weather: weather)
        let offered = ranking.options.compactMap { option in found.paths.first { $0.pathID == option.routeId } }
        let baselineLabels = preference?.preset == .stayIndoors ? found.baselineLabels
            : found.baselineLabels.filter { $0 != .allIndoor }
        return PreviewRanking(ranking: ranking, paths: offered, baselineLabels: baselineLabels)
    }

    public mutating func applyPreview(_ preview: PreviewRanking, search: RouteSearch, now: Date,
                                      preservingSelection: Bool = false) -> [RankedRoute] {
        guard state == .planned, preview.ranking.tripId == id.uuidString else { return [] }
        let previousSelection = selectedPathID
        attachOptions(offeredPaths: preview.paths, baselineLabels: preview.baselineLabels, now: now, search: search)
        let ranked = preview.ranking.options.compactMap { option in
            options.first { $0.path.pathID == option.routeId }.map {
                RankedRoute(route: $0, explanation: option.explanation)
            }
        }
        if !(preservingSelection && selectedPathID == previousSelection),
           let top = ranked.first, top.route.path.pathID != selectedPathID {
            activate(top.route)
        }
        return ranked
    }

    private init(id: UUID, destination: ResolvedEndpoint, constraints: Constraints, positioning: Positioning,
                 baseline: Route, indoorPositioningMode: IndoorPositioningMode) {
        destinationPoint = baseline.path.destinationPoint
        self.indoorPositioningMode = indoorPositioningMode
        self.id = id
        self.destination = destination
        self.constraints = constraints
        self.positioning = positioning
        activeRoute = baseline
        routeHistory = [baseline]
        options = [baseline]
        optionLabels = [baseline.path.pathID: baseline.path.labels]
        selectedPathID = baseline.path.pathID
        leg = Self.firstLeg(of: baseline, positioning)
        events = [Event(from: .planned, to: .planned, trigger: .plan)]
    }

    public var positioningRuns: Bool {
        guard [.started, .tracking, .deviated].contains(state) else { return false }
        return Self.requiresPositioning(leg)
    }

    public var currentInstruction: RouteInstruction { activeRoute.instructions[stepIndex] }
    public var remainingInstructions: [RouteInstruction] { Array(activeRoute.instructions[stepIndex...]) }
    public var currentRouteLeg: RouteLeg { activeRoute.leg(atStep: stepIndex) }
    public var remainingTimeMS: Int { remainingInstructions.reduce(0) { $0 + $1.timeMS } }
    public var isOnFinalStep: Bool { stepIndex == activeRoute.instructions.count - 1 }
    /// True once the route won't leave its last indoor stretch, where NAV-6 offers "I've arrived".
    public var isOnFinalIndoorLeg: Bool {
        guard let last = activeRoute.legs.last, last.mode == .indoor else { return false }
        return last.instructions.contains(stepIndex)
    }
    public var offersManualArrival: Bool { isOnFinalStep || isOnFinalIndoorLeg }
    /// Tapping past a step confirms its end, so this is the last place the user is known to have reached.
    public var lastConfirmedLandmark: Room? { activeRoute.instructions[..<stepIndex].last { $0.landmark != nil }?.landmark }
    /// One choice per room along the route, in walking order, for "Fix my location".
    public var routeLandmarks: [Room] {
        var seen = Set<String>()
        return activeRoute.instructions.compactMap(\.landmark).filter { seen.insert($0.roomID).inserted }
    }
    /// The reroute start when the user doesn't say otherwise. A temporary node has no ID to reuse, and appears only at a
    /// route's ends, so those come from the route.
    public var currentStepOrigin: ResolvedEndpoint {
        let path = activeRoute.path
        let isOutdoor = currentRouteLeg.mode == .outdoor
        let origin: Endpoint = switch currentInstruction.edgeOccurrences.first.map({ path.nodeIDs[$0] }) {
        case .some(let node) where node >= 0: Endpoint(node: node)
        case .some: activeRoute.origin
        case nil where isOnFinalStep:
            path.nodeIDs.last.flatMap { $0 >= 0 ? Endpoint(node: $0) : nil }
                ?? Endpoint(x: path.destinationPoint.x, y: path.destinationPoint.y)
        case nil: activeRoute.origin
        }
        return ResolvedEndpoint(type: isOutdoor ? .outdoorPoint : .indoorRoom, endpoint: origin, room: nil)
    }

    /// The labels of the option the user picked, which every reroute keeps asking for.
    public var pickedLabels: [SearchLabel] { optionLabels[selectedPathID] ?? [] }

    /// A hold further off than it could ever be set means the clock moved back, which must not silence reroutes.
    public func isHeld(at now: Date) -> Bool {
        holdUntil.map { now < $0 && $0.timeIntervalSince(now) <= Self.holdDuration } ?? false
    }

    /// Ranking's result, in a second step because `alternativeRoutes` needs the baseline path first. `rankRoutes` is
    /// async, so a late result isn't a caller mistake: after Go only the baseline's labels apply, and in `arrived` or
    /// `ended` it does nothing. A baseline keeps exclude-stairs but not mostly-outdoor, because ranking requests the
    /// first only when the user asks and the second on every run; `planTrip` settles all-indoor, which depends on the preset.
    public mutating func attachOptions(offeredPaths: [RoutePath], baselineLabels: [SearchLabel], now: Date,
                                       search: RouteSearch) {
        precondition(offeredPaths.count <= 3, "ranking offers at most 3 options")
        guard ![.arrived, .ended].contains(state) else { return }
        let baseline = options[0]
        optionLabels[baseline.path.pathID] = baseline.path.labels + baselineLabels.filter { $0 != .mostlyOutdoor }
        guard state == .planned else { return }

        var kept = [baseline]
        for path in offeredPaths where !kept.contains(where: { $0.path.pathID == path.pathID })
            && path.nodeIDs.first == baseline.path.nodeIDs.first && path.destinationPoint == destinationPoint
            && search.meetsConstraints(path, constraints) {
            kept.append(options.first { $0.path.pathID == path.pathID }
                ?? search.makeRoute(path, tripID: id, role: .alternative, origin: baseline.origin,
                                   destination: destination.room, now: now))
            optionLabels[path.pathID] = path.labels
        }
        options = kept
        let keptIDs = Set(kept.map(\.path.pathID))
        optionLabels = optionLabels.filter { keptIDs.contains($0.key) }
        if !keptIDs.contains(selectedPathID) { activate(baseline) }
    }

    public mutating func selectOption(_ pathID: String) throws {
        guard state == .planned else { throw SessionError.invalidOperation }
        guard let option = options.first(where: { $0.path.pathID == pathID }) else { throw SessionError.unknownOption }
        activate(option)
    }

    public mutating func start() throws { try move(to: .started, trigger: .go) }

    /// GPS starts on an outdoor leg, but tracking begins only with a sufficiently accurate nearby fix.
    public mutating func gpsFix(accuracyM: Double, distanceToLegM: Double) throws {
        guard state == .started, case .outdoor(positioningEnabled: true) = leg else {
            throw SessionError.invalidOperation
        }
        guard accuracyM <= 20, distanceToLegM <= 30 else { throw SessionError.inaccurateFix }
        try move(to: .tracking, trigger: .gpsAccurate)
    }

    public mutating func indoorPosition(confidence: Double) throws {
        guard state == .started, case .indoor(positioningEnabled: true) = leg else {
            throw SessionError.invalidOperation
        }
        guard confidence >= 0.8 else { throw SessionError.inaccurateFix }
        try move(to: .tracking, trigger: .indoorPositionConfident)
    }

    /// Manual guidance advances steps while remaining in `started`. A tap past a leg's last step ends that leg, so a
    /// positioned leg can't be tapped through; the last step stops here, because only NAV-6 can arrive.
    public mutating func advanceStep() throws {
        guard state == .started, !Self.requiresPositioning(leg), !isOnFinalStep else {
            throw SessionError.invalidOperation
        }
        stepIndex += 1
        events.append(Event(from: state, to: state, trigger: .stepAdvanced))
        let next = Self.leg(outdoor: currentRouteLeg.mode == .outdoor, positioning)
        guard next != leg else { return }
        leg = next
        clearHold()
        try move(to: .started, trigger: .legEnded)
    }

    /// Jumps to the first step of the next leg of that kind, and stays put when none is ahead: "I'm inside" can be said
    /// where the route doesn't expect it. A new leg shouldn't inherit the old one's hold or failure.
    public mutating func advanceLeg(to next: LegKind) throws {
        try advanceLeg(to: next, trigger: next == .indoor ? .userInside : .userOutside)
    }

    /// Keeps the guidance mode aligned with a route step after a tap or a route-progress update.
    public mutating func followRouteLeg(to next: LegKind) throws {
        try advanceLeg(to: next, trigger: .legEnded)
    }

    private mutating func advanceLeg(to next: LegKind, trigger: Trigger) throws {
        guard isGuiding else { throw SessionError.invalidOperation }
        leg = Self.leg(outdoor: next == .outdoor, positioning)
        let mode: RouteLeg.Mode = next == .outdoor ? .outdoor : .indoor
        let current = currentRouteLeg
        if current.mode != mode, let target = activeRoute.legs.first(where: {
            $0.mode == mode && !$0.instructions.isEmpty && $0.instructions.lowerBound >= current.instructions.upperBound
        }) {
            stepIndex = target.instructions.lowerBound
        }
        clearHold()
        resetLegEvidence()
        try move(to: .started, trigger: trigger)
    }

    /// Doesn't enter `deviated` during a hold, so the user isn't prompted again until it ends. Level-based: NAV-3 calls
    /// this on each qualifying fix, because nothing fires when a hold ends.
    public mutating func reportOffRoute(now: Date) throws {
        guard state == .tracking || state == .deviated else { throw SessionError.invalidOperation }
        guard state == .tracking, !isHeld(at: now) else { return }
        try move(to: .deviated, trigger: .offRouteConfirmed)
    }

    /// `tracking → tracking` isn't a legal move, so a hold clears in place with a same-state event. Checks the stored
    /// failure as well as the hold, so a failure outlasting its hold still clears. A route known to be blocked keeps
    /// both: being near it resolves nothing, and retrying sooner would only fail again.
    public mutating func reportBackOnRoute(now: Date) throws {
        guard isGuiding else { throw SessionError.invalidOperation }
        guard state == .deviated || (!activeRouteBlocked && (isHeld(at: now) || lastRerouteFailure != nil)) else { return }
        if !activeRouteBlocked { clearHold() }
        if state == .deviated {
            try move(to: .tracking, trigger: .backOnRoute)
        } else {
            events.append(Event(from: state, to: state, trigger: .backOnRoute))
        }
    }

    /// Automatic: valid only after a confirmed deviation, and dropped rather than queued when gated, because a queued
    /// position would be stale. With no origin it throttles and records the cause, so a user with no usable position
    /// is visible rather than silently stuck.
    public mutating func rerouteOffRoute(origin: ResolvedEndpoint?, now: Date,
                                         search: RouteSearch) throws -> RerouteResult {
        try rerouteOffRoute(origin: origin, now: now, search: search, originLocation: nil)
    }

    private mutating func rerouteOffRoute(origin: ResolvedEndpoint?, now: Date, search: RouteSearch,
                                          originLocation: RouteSearch.Location?) throws -> RerouteResult {
        // A confirmed GPS deviation can happen before the first fix close enough to start tracking.
        guard state == .deviated || (state == .started && originLocation != nil) else { throw SessionError.invalidOperation }
        guard origin?.type ?? .outdoorPoint == .outdoorPoint else { throw SessionError.notAnOutdoorOrigin }
        guard !isGated(at: now, hasOrigin: origin != nil) else { return .suppressed }
        guard let origin else { return holdForNoKnownOrigin(now) }
        // Pass the same snapped location used for the distance check so the reroute begins there.
        return try reroute(from: origin.endpoint, reason: .offRoute, constraints, now, search,
                           originLocation: originLocation)
    }

    /// Automatic retry of a route known to be blocked, so a position that becomes known later is used at once.
    public mutating func rerouteBlockedRoute(origin: ResolvedEndpoint, now: Date,
                                             search: RouteSearch) throws -> RerouteResult {
        guard isGuiding, activeRouteBlocked else { throw SessionError.invalidOperation }
        guard origin.type == .outdoorPoint else { throw SessionError.notAnOutdoorOrigin }
        guard !isGated(at: now, hasOrigin: true) else { return .suppressed }
        return try reroute(from: origin.endpoint, reason: .exclusionAdded, constraints, now, search)
    }

    public mutating func rerouteFromHere(origin: ResolvedEndpoint, now: Date,
                                         search: RouteSearch) throws -> RerouteResult {
        guard isGuiding else { throw SessionError.invalidOperation }
        return try reroute(from: origin.endpoint, reason: .userRequest, constraints, now, search)
    }

    /// Starts from the entrance's inside node, so the door's 10 s isn't charged again. Nobody can have come in through
    /// an exit-only door.
    public mutating func rerouteFromDoor(entranceID: String, now: Date, search: RouteSearch) throws -> RerouteResult {
        guard isGuiding else { throw SessionError.invalidOperation }
        let inside = try search.entranceInsideNode(entranceID)
        return try reroute(from: Endpoint(node: inside), reason: .differentEntrance, constraints, now, search)
    }

    /// Records the exclusion before anything else, so it stands whatever happens next. Only a new element on the
    /// active route marks it blocked, or any later report would trigger a reroute once a blocked route had been kept.
    /// The whole route is checked, because the session has no reliable progress on tap-to-advance legs.
    public mutating func reportUnavailable(_ report: UnavailableReport, origin: ResolvedEndpoint?, now: Date,
                                           search: RouteSearch) throws -> RerouteResult {
        guard isGuiding else { throw SessionError.invalidOperation }
        let reported = try search.expand(report)
        let added = Constraints(
            excludedEdges: reported.excludedEdges.filter { !constraints.excludedEdges.contains($0) },
            excludedVerticalLinks: reported.excludedVerticalLinks.filter { !constraints.excludedVerticalLinks.contains($0) })
        // A selected door isn't on the route, which ends outside it, but reporting it can still change where the route ends.
        let merged = Constraints(stepFree: constraints.stepFree, minWidthM: constraints.minWidthM,
                                 excludedEdges: constraints.excludedEdges + added.excludedEdges,
                                 excludedVerticalLinks: constraints.excludedVerticalLinks + added.excludedVerticalLinks)
        let selectedDoorBlocked = destination.endpoint.entranceEdgeID.map(added.excludedEdges.contains) ?? false
            && search.hasOtherEntrance(destination.endpoint, constraints: merged)
        let newOnRoute = search.uses(activeRoute.path, added) || selectedDoorBlocked
        spanTravel.merge(search.travelDirections(on: activeRoute.path, reported)) { first, _ in first }
        constraints = merged
        activeRouteBlocked = activeRouteBlocked || newOnRoute
        events.append(Event(from: state, to: state, trigger: .unavailableReported))
        guard activeRouteBlocked else { return .recorded }
        if let origin { return try reroute(from: origin.endpoint, reason: .exclusionAdded, constraints, now, search) }
        return newOnRoute ? holdForNoKnownOrigin(now) : .recorded
    }

    /// Dropped only if a route is found, so a failed attempt never removes an accessibility rule. Never touches
    /// exclusions.
    public mutating func relaxConstraint(_ relaxation: Relaxation, origin: ResolvedEndpoint, now: Date,
                                         search: RouteSearch) throws -> RerouteResult {
        guard isGuiding else { throw SessionError.invalidOperation }
        let isSet = switch relaxation {
        case .stepFree: constraints.stepFree
        case .minWidth: constraints.minWidthM != nil
        case .both: constraints.isConstrained
        }
        guard isSet else { throw SessionError.constraintNotSet }
        let relaxed = Constraints(stepFree: constraints.stepFree && relaxation == .minWidth,
                                  minWidthM: relaxation == .stepFree ? constraints.minWidthM : nil,
                                  excludedEdges: constraints.excludedEdges,
                                  excludedVerticalLinks: constraints.excludedVerticalLinks)
        let result = try reroute(from: origin.endpoint, reason: .userRequest, relaxed, now, search)
        if case .switched = result {
            constraints = relaxed
            events.append(Event(from: state, to: state, trigger: .constraintRelaxed))
        }
        return result
    }

    public mutating func pause() throws {
        guard isGuiding else { throw SessionError.invalidOperation }
        resetArrivalCountdown()
        deviationStartedAt = nil
        pausedState = state
        try move(to: .paused, trigger: .appSuspended)
    }

    public mutating func resume() throws {
        guard state == .paused else { throw SessionError.invalidOperation }
        try move(to: pausedState ?? .started, trigger: .resumed)
        pausedState = nil
    }

    /// NAV-6 owns the arrival decision; the session accepts only its signal or the user's explicit action.
    public mutating func arrive(by trigger: Trigger) throws {
        guard trigger == .userArrived else { throw SessionError.invalidOperation }
        try acceptArrival(trigger: trigger)
    }

    /// Starts tracking, moves outdoor steps forward, and passes the original reading to NAV-6.
    public mutating func receive(_ fix: LocationFix, receivedAt: Date) throws {
        _ = try receiveOutdoorFix(fix, receivedAt: receivedAt)
    }

    // Use recent, newer readings for progress. NAV-6 gets the original point and times for its own arrival check.
    private mutating func receiveOutdoorFix(_ fix: LocationFix, receivedAt: Date) throws -> Bool {
        guard isGuiding, case .outdoor(positioningEnabled: true) = leg else { return false }

        // Steps only move forward, so an old sample must never move the user past an instruction.
        let isCurrent = (0...LocationFix.maximumAge).contains(receivedAt.timeIntervalSince(fix.sampledAt))
            && (lastOutdoorSampleAt.map { fix.sampledAt > $0 } ?? true)
            && fix.point.x.isFinite && fix.point.y.isFinite && fix.accuracyM.isFinite && fix.accuracyM >= 0
        if isCurrent {
            lastOutdoorSampleAt = fix.sampledAt
            let current = currentRouteLeg
            if current.mode == .outdoor, fix.isAccurate,
               let nearest = activeRoute.nearestEdge(to: fix.point, in: current.edgeOccurrences), nearest.distanceM <= 30 {
                if state == .started { try move(to: .tracking, trigger: .gpsAccurate) }
                if state == .tracking { advanceOutdoorStep(to: fix.point) }
            }
        }

        // NAV-6 uses the original sample and its own rules, including when to reset its countdown.
        try arrivalGPS(point: fix.point, accuracyM: fix.accuracyM, sampledAt: fix.sampledAt.timeIntervalSinceReferenceDate,
                       receivedAt: receivedAt.timeIntervalSinceReferenceDate)
        return isCurrent
    }

    /// Live guidance checks arrival first, then measures deviation using the snapped point on the outdoor network.
    // Time a deviation only when the snapped point is farther away than both 15 metres and the estimated GPS error.
    public mutating func receive(_ fix: LocationFix?, receivedAt: Date,
                                 resolver: EndpointResolver) throws -> RerouteResult? {
        guard isGuiding else { return nil }
        guard let fix, (0...LocationFix.maximumAge).contains(receivedAt.timeIntervalSince(fix.sampledAt)) else {
            deviationStartedAt = nil
            resetLegEvidence()
            return nil
        }
        if currentRouteLeg.mode == .indoor {
            try updateIndoorExit(fix, resolver: resolver)
            return nil
        }
        guard case .outdoor(positioningEnabled: true) = leg else { return nil }
        let previousSample = lastOutdoorSampleAt
        guard try receiveOutdoorFix(fix, receivedAt: receivedAt), isGuiding, currentRouteLeg.mode == .outdoor else {
            deviationStartedAt = nil
            return nil
        }

        try updateIndoorEntry(fix, resolver: resolver)
        guard currentRouteLeg.mode == .outdoor else { return nil }

        let search = resolver.search
        guard let location = resolver.outdoorSnap(for: fix.point, constraints: constraints),
              let point = search.point(at: location),
              let nearest = activeRoute.nearestEdge(to: point, in: currentRouteLeg.edgeOccurrences) else {
            deviationStartedAt = nil
            return nil
        }

        // A weak fix with a large error radius is not enough to confirm recovery after a reroute.
        if fix.isAccurate, nearest.distanceM <= 15 {
            attemptedDeviationReroute = false
            try reportBackOnRoute(now: receivedAt)
        }
        guard !attemptedDeviationReroute else { return nil }
        guard nearest.distanceM > max(15, fix.accuracyM) else {
            deviationStartedAt = nil
            return nil
        }

        // A gap leaves no evidence of continuous deviation. This fix can start a fresh ten seconds.
        let startedAt: Date
        if let began = deviationStartedAt, let previousSample, fix.sampledAt.timeIntervalSince(previousSample) <= 5 {
            startedAt = began
        } else {
            startedAt = fix.sampledAt
            deviationStartedAt = startedAt
        }
        // After ten seconds of qualifying readings, request a reroute. An accurate return can allow a later episode.
        guard fix.sampledAt.timeIntervalSince(startedAt) >= 10 else { return nil }

        if state == .tracking { try reportOffRoute(now: receivedAt) }
        guard state == .deviated || state == .started else { return nil }
        let origin = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: point.x, y: point.y), room: nil)
        let result = try rerouteOffRoute(origin: origin, now: receivedAt, search: search, originLocation: location)
        // A hold or rate limit can suppress a request before search; wait for another qualifying fix.
        guard result != .suppressed else { return nil }
        attemptedDeviationReroute = true
        deviationStartedAt = nil
        return result
    }

    private mutating func updateIndoorEntry(_ fix: LocationFix, resolver: EndpointResolver) throws {
        guard let indoor = immediateLeg(after: currentRouteLeg, mode: .indoor),
              let outdoorEdge = currentRouteLeg.edgeOccurrences.last,
              let doorPoint = activeRoute.geometry[outdoorEdge].points.last,
              let buildingID = destination.room?.buildingID ?? destination.endpoint.building else {
            resetDoorEvidence()
            return
        }
        let distance = hypot(fix.point.x - doorPoint.x, fix.point.y - doorPoint.y)
        guard distance <= 18 else { resetDoorEvidence(); return }
        if let selectedEntrance = entranceID(in: indoor, resolver: resolver),
           let otherEntrance = resolver.nearbyEntrance(to: fix.point, in: buildingID,
                                                      excluding: selectedEntrance, within: 18),
           otherEntrance.distanceM < distance { return }

        let stopped = stoppedNearDoor(fix)
        let lowAccuracyAtDoor = fix.accuracyM.isFinite && fix.accuracyM > 20 && fix.accuracyM <= 100
        let insideTarget = resolver.isInsideBuilding(fix.point, buildingID: buildingID)
        let progressedToDoor = fix.isAccurate && distance <= 8
        guard insideTarget || lowAccuracyAtDoor || stopped || progressedToDoor else { return }
        guard indoor.instructions.lowerBound >= currentRouteLeg.instructions.upperBound else { return }
        try advanceLeg(to: .indoor, trigger: .entranceReached)
    }

    private mutating func updateIndoorExit(_ fix: LocationFix, resolver: EndpointResolver) throws {
        guard fix.isAccurate, let outdoor = immediateLeg(after: currentRouteLeg, mode: .outdoor),
              let exitPoint = activeRoute.geometry[outdoor.edgeOccurrences.lowerBound].points.first,
              let floorID = currentRouteLeg.floorID,
              let buildingID = resolver.graph.floors.first(where: { $0.floorID == floorID })?.buildingID,
              stepIndex == currentRouteLeg.instructions.upperBound - 1 else {
            outsideStartedAt = nil
            outsideSampleAt = nil
            return
        }

        let nearRouteExit = hypot(fix.point.x - exitPoint.x, fix.point.y - exitPoint.y) <= 15
        let outsideBuilding = resolver.isOutsideBuilding(fix.point, buildingID: buildingID, marginM: 2)
        if nearRouteExit && outsideBuilding {
            try advanceLeg(to: .outdoor, trigger: .exitReached)
            return
        }

        guard resolver.isOutsideBuilding(fix.point, buildingID: buildingID, marginM: 10) else {
            outsideStartedAt = nil
            outsideSampleAt = nil
            return
        }
        if let outsideSampleAt,
           (fix.sampledAt.timeIntervalSince(outsideSampleAt) > 3 || fix.sampledAt <= outsideSampleAt) {
            outsideStartedAt = nil
        }
        if outsideStartedAt == nil { outsideStartedAt = fix.sampledAt }
        outsideSampleAt = fix.sampledAt
        if let outsideStartedAt, fix.sampledAt.timeIntervalSince(outsideStartedAt) >= 10 {
            try advanceLeg(to: .outdoor, trigger: .exitReached)
        }
    }

    private func immediateLeg(after current: RouteLeg, mode: RouteLeg.Mode) -> RouteLeg? {
        guard let index = activeRoute.legs.firstIndex(of: current),
              let next = activeRoute.legs.dropFirst(index + 1).first(where: { !$0.instructions.isEmpty }) else { return nil }
        return next.mode == mode && !next.instructions.isEmpty ? next : nil
    }

    private func entranceID(in leg: RouteLeg, resolver: EndpointResolver) -> String? {
        leg.edgeOccurrences.lazy.compactMap { occurrence in
            let half = activeRoute.path.halfEdges[occurrence]
            guard let position = resolver.search.index.edgeOf[half.edgeID],
                  resolver.search.index.edges[position].transitionType == .entrance else { return nil }
            return resolver.search.index.refOf[position]
        }.first
    }

    private mutating func stoppedNearDoor(_ fix: LocationFix) -> Bool {
        if let doorStopSampleAt,
           (fix.sampledAt.timeIntervalSince(doorStopSampleAt) > 3 || fix.sampledAt <= doorStopSampleAt) {
            doorStopStartedAt = nil
        }
        if let doorStopPoint, hypot(fix.point.x - doorStopPoint.x, fix.point.y - doorStopPoint.y) > 1.5 {
            doorStopStartedAt = nil
        }
        if doorStopStartedAt == nil { doorStopStartedAt = fix.sampledAt }
        doorStopSampleAt = fix.sampledAt
        doorStopPoint = fix.point
        return doorStopStartedAt.map { fix.sampledAt.timeIntervalSince($0) >= 4 } ?? false
    }

    private mutating func resetDoorEvidence() {
        doorStopStartedAt = nil
        doorStopSampleAt = nil
        doorStopPoint = nil
    }

    private mutating func resetLegEvidence() {
        resetDoorEvidence()
        outsideStartedAt = nil
        outsideSampleAt = nil
    }

    /// Takes the earliest step close to as near as any: a route can double back alongside itself, and a jump ahead onto a
    /// parallel path couldn't be undone, since steps only move forward. Stops at the leg's last step for "I'm inside".
    // Prefer an earlier section within ten metres of the best match to avoid skipping steps where the route doubles back.
    private mutating func advanceOutdoorStep(to point: MapPoint) {
        let current = currentRouteLeg
        let steps = activeRoute.instructions.indices.filter { current.instructions.contains($0) && $0 > stepIndex }
        let span = max(current.edgeOccurrences.lowerBound, currentInstruction.edgeOccurrences.first ?? 0)..<current.edgeOccurrences.upperBound
        guard !span.isEmpty, let nearest = activeRoute.nearestEdge(to: point, in: span) else { return }
        let earliest = span.first { occurrence in
            activeRoute.nearestEdge(to: point, in: occurrence..<(occurrence + 1)).map { $0.distanceM <= nearest.distanceM + 10 } ?? false
        } ?? nearest.occurrence
        guard let reached = steps.last(where: { activeRoute.instructions[$0].edgeOccurrences.first.map { $0 <= earliest } ?? false }) else { return }
        stepIndex = reached
        events.append(Event(from: state, to: state, trigger: .stepAdvanced))
    }

    /// LOC-A2 owns the indoor evidence; suggest mode must never end a trip automatically.
    public mutating func indoorArrivalSignal() throws {
        guard destination.type == .indoorRoom, indoorPositioningMode == .automatic,
              state != .paused else { return }
        try acceptArrival(trigger: .arrivalRule)
    }

    /// Times use the same monotonic clock; missing samples cannot count as evidence of remaining nearby.
    public mutating func arrivalGPS(point: MapPoint?, accuracyM: Double, sampledAt: TimeInterval,
                                    receivedAt: TimeInterval) throws {
        guard destination.type == .outdoorPoint, isGuiding else { return }
        guard let point, point.x.isFinite, point.y.isFinite,
              accuracyM.isFinite, (0...20).contains(accuracyM),
              sampledAt.isFinite, receivedAt.isFinite,
              (0...2).contains(receivedAt - sampledAt),
              lastGPSAt.map({ sampledAt > $0 }) ?? true else {
            resetArrivalCountdown()
            return
        }
        guard hypot(point.x - destinationPoint.x, point.y - destinationPoint.y) <= 15 else {
            arrivalAwaitsDeparture = false
            resetArrivalCountdown()
            return
        }
        guard !arrivalAwaitsDeparture else { return }
        if let lastGPSAt, sampledAt - lastGPSAt > 2 { resetArrivalCountdown() }
        if arrivalStartedAt == nil { arrivalStartedAt = sampledAt }
        lastGPSAt = sampledAt
        if let arrivalStartedAt, sampledAt - arrivalStartedAt >= 5 {
            try acceptArrival(trigger: .arrivalRule)
        }
    }

    private mutating func resetArrivalCountdown() {
        arrivalStartedAt = nil
        lastGPSAt = nil
    }

    private mutating func acceptArrival(trigger: Trigger) throws {
        guard state != .arrived, state != .ended else { return }
        guard state != .planned else { throw SessionError.invalidOperation }
        try move(to: .arrived, trigger: trigger)
        arrivalResult = ArrivalResult(sessionID: id, destination: destination)
        resetArrivalCountdown()
    }

    /// "Not here? Continue directions": back to the final step with nothing recorded, because a trip counts as arrived
    /// only when it ends.
    public mutating func undoArrival() throws {
        guard state == .arrived else { throw SessionError.invalidOperation }
        try move(to: .started, trigger: .arrivalUndone)
        stepIndex = activeRoute.instructions.count - 1
        leg = Self.leg(outdoor: currentRouteLeg.mode == .outdoor, positioning)
        arrivalResult = nil
        arrivalAwaitsDeparture = destination.type == .outdoorPoint
    }

    /// Guarded here, because the table also lets `cancel` end an active trip and only an arrived one can finish.
    public mutating func finishArrival() throws {
        guard state == .arrived else { throw SessionError.invalidTransition(state, .ended) }
        try move(to: .ended, trigger: .arrivalScreenDismissed)
    }

    /// A trip that arrived ends by dismissing the arrival screen, so it is never logged as cancelled.
    public mutating func cancel() throws {
        guard state != .arrived else { throw SessionError.invalidTransition(state, .ended) }
        try move(to: .ended, trigger: .cancelled)
    }

    /// The archive expires sessions that have been inactive for more than two hours.
    public mutating func timeOut() throws {
        guard state != .arrived, state != .ended else { throw SessionError.invalidOperation }
        try move(to: .ended, trigger: .timedOut)
    }

    private var isGuiding: Bool { [.started, .tracking, .deviated].contains(state) }

    /// A coordinate request can be up to 20 m off the network, so re-snapping it could end a reroute beyond the arrival
    /// radius. Reroutes aim at the fixed arrival point instead; a room or selected entrance is already exact.
    private var routingDestination: Endpoint {
        guard case .point = destination.endpoint.place else { return destination.endpoint }
        return Endpoint(x: destinationPoint.x, y: destinationPoint.y, maxSnapDistanceM: destination.endpoint.maxSnapDistanceM)
    }

    private static func requiresPositioning(_ leg: Leg) -> Bool {
        switch leg {
        case .outdoor(let enabled): enabled
        case .indoor(let enabled): enabled
        }
    }

    private static func leg(outdoor: Bool, _ positioning: Positioning) -> Leg {
        outdoor ? .outdoor(positioningEnabled: positioning.outdoor) : .indoor(positioningEnabled: positioning.indoor)
    }

    private static func firstLeg(of route: Route, _ positioning: Positioning) -> Leg {
        leg(outdoor: route.firstLegIsOutdoor, positioning)
    }

    /// Rederives the leg, so an all-indoor option can't keep an outdoor first leg.
    private mutating func activate(_ option: Route) {
        activeRoute = option
        selectedPathID = option.path.pathID
        routeHistory.append(option)
        leg = Self.firstLeg(of: option, positioning)
        events.append(Event(from: state, to: state, trigger: .selectOption))
    }

    private mutating func clearHold() {
        holdUntil = nil
        lastRerouteFailure = nil
    }

    /// A hold from having no known position is waived once there is one. Manual reroutes never come through here.
    private func isGated(at now: Date, hasOrigin: Bool) -> Bool {
        let held = isHeld(at: now) && !(hasOrigin && lastRerouteFailure == .noKnownOrigin)
        // A negative gap means the clock moved back, which must not silence reroutes either.
        return held || (lastRerouteAt.map { (0..<Self.rerouteInterval).contains(now.timeIntervalSince($0)) } ?? false)
    }

    /// No search ran, so the state stays put and the rate-limit window doesn't start: the retry runs as soon as a
    /// position is known.
    private mutating func holdForNoKnownOrigin(_ now: Date) -> RerouteResult {
        holdUntil = now.addingTimeInterval(Self.holdDuration)
        lastRerouteFailure = .noKnownOrigin
        events.append(Event(from: state, to: state, trigger: .rerouteFailed))
        return .keptRoute(.noKnownOrigin)
    }

    /// Only once a search succeeds, so a failed attempt leaves the trip's destination alone. The five seconds restart,
    /// because they were spent near a door that is no longer the goal.
    private mutating func adoptEntrance(_ target: Endpoint, _ search: RouteSearch) {
        guard let door = target.entranceEdgeID, door != destination.endpoint.entranceEdgeID,
              let point = search.nodePoint(target) else { return }
        destination = ResolvedEndpoint(type: destination.type, endpoint: target, room: destination.room,
                                       noIndoorDirections: destination.noIndoorDirections)
        destinationPoint = point
        resetArrivalCountdown()
    }

    /// Every trigger ends up here. The session never arrives from a reroute: `destination_reached` means within 5 m of
    /// walked length, while NAV-6 requires more and says the trip must never end before that. A reroute also can't skip
    /// the check that a GPS fix is good enough, so only a same-kind positioned leg already being tracked stays tracked.
    private mutating func reroute(from origin: Endpoint, reason: Route.RerouteReason, _ requested: Constraints,
                                  _ now: Date, _ search: RouteSearch,
                                  originLocation: RouteSearch.Location? = nil) throws -> RerouteResult {
        let prior = state
        try move(to: .rerouting, trigger: .rerouteRequested)
        lastRerouteAt = now
        let kept: State = prior == .started ? .started : .tracking
        let failure: RerouteFailure
        let target = search.reroutingEntrance(routingDestination, from: origin, constraints: requested,
                                               originLocation: originLocation)
        switch search.reroute(from: origin, to: target, constraints: requested,
                              pickedLabels: pickedLabels, spanTravel: spanTravel, originLocation: originLocation) {
        case .path(let path):
            let route = search.makeRoute(path, tripID: id, role: .reroute, origin: origin, destination: destination.room,
                                         supersedes: activeRoute.routeID, reason: reason, usesExcludedEdges: search.uses(path, requested), now: now)
            adoptEntrance(target, search)
            let next = Self.firstLeg(of: route, positioning)
            let stayTracking = prior != .started && next == leg && Self.requiresPositioning(next)
            lastRerouteChangeMS = route.path.metrics.timeMS - remainingTimeMS
            activeRoute = route
            routeHistory.append(route)
            leg = next
            // Past the 0 m start step: the user is already walking, and it keeps the origin as the last confirmed place.
            stepIndex = 1
            clearHold()
            activeRouteBlocked = false
            try move(to: stayTracking ? .tracking : .started, trigger: .rerouteSucceeded)
            return .switched(route)
        case .destinationReached, .samePlace:
            adoptEntrance(target, search)
            holdUntil = now.addingTimeInterval(Self.holdDuration)
            lastRerouteFailure = nil
            try move(to: kept, trigger: .rerouteDestinationReached)
            return .atDestination
        case .noRouteUnderConstraints(let relaxations): failure = .noRouteUnderConstraints(relaxations)
        case .noRoute: failure = .noRoute
        case .privateAccessOnly: failure = .privateAccessOnly
        case .unresolvedEndpoint: failure = .unresolvedEndpoint
        case .blockedByExclusions: failure = .blockedByExclusions
        }
        holdUntil = now.addingTimeInterval(Self.holdDuration)
        lastRerouteFailure = failure
        try move(to: kept, trigger: .rerouteFailed)
        return .keptRoute(failure)
    }

    private mutating func move(to next: State, trigger: Trigger) throws {
        let allowed: Bool = switch (state, next) {
        case (.planned, .started), (.planned, .ended),
             (.started, .tracking), (.started, .rerouting), (.started, .arrived), (.started, .paused), (.started, .started),
             (.started, .ended),
             (.tracking, .started), (.tracking, .deviated), (.tracking, .rerouting), (.tracking, .paused), (.tracking, .arrived),
             (.tracking, .ended),
             (.deviated, .tracking), (.deviated, .rerouting), (.deviated, .paused), (.deviated, .started), (.deviated, .arrived),
             (.deviated, .ended),
             (.rerouting, .tracking), (.rerouting, .started),
             (.paused, .started), (.paused, .tracking), (.paused, .deviated), (.paused, .ended), (.paused, .arrived),
             (.arrived, .started), (.arrived, .ended): true
        default: false
        }
        guard allowed else { throw SessionError.invalidTransition(state, next) }
        let previous = state
        state = next
        // Clear the timer and reroute record when guidance changes legs, arrives, or ends.
        if trigger == .legEnded || trigger == .entranceReached || trigger == .exitReached
            || trigger == .userInside || trigger == .userOutside || next == .arrived || next == .ended {
            deviationStartedAt = nil
            lastOutdoorSampleAt = nil
            attemptedDeviationReroute = false
        }
        events.append(Event(from: previous, to: next, trigger: trigger))
    }
}

extension NavigationSession {
    /// A copy of the preview or active guidance. Position samples and rate-limit timers are transient.
    public struct Checkpoint: Sendable, Codable {
        fileprivate let version: Int
        fileprivate let state: State
        fileprivate let destination: ResolvedEndpoint
        fileprivate let destinationPoint: MapPoint
        fileprivate let positioning: Positioning
        fileprivate let indoorPositioningMode: IndoorPositioningMode
        fileprivate let leg: Leg
        fileprivate let constraints: Constraints
        fileprivate let routeHistory: [Route]
        fileprivate let options: [Route]
        fileprivate let optionLabels: [String: [SearchLabel]]
        fileprivate let selectedPathID: String
        fileprivate let stepIndex: Int
        fileprivate let events: [Event]
        fileprivate let activeRouteBlocked: Bool
        fileprivate let spanTravel: [Int: Bool]
        fileprivate let arrivalAwaitsDeparture: Bool

        public var sessionID: UUID? { options.first?.tripID }
        public var currentState: State { state }
        public var eventHistory: [Event] { events }
    }

    public func checkpoint() -> Checkpoint? {
        guard state == .planned || isGuiding || state == .paused else { return nil }
        return Checkpoint(version: 1, state: state, destination: destination, destinationPoint: destinationPoint,
                          positioning: positioning, indoorPositioningMode: indoorPositioningMode, leg: leg,
                          constraints: constraints, routeHistory: routeHistory, options: options,
                          optionLabels: optionLabels, selectedPathID: selectedPathID, stepIndex: stepIndex,
                          events: events, activeRouteBlocked: activeRouteBlocked, spanTravel: spanTravel,
                          arrivalAwaitsDeparture: arrivalAwaitsDeparture)
    }

    /// The caller checks the map package before restoring because route and exclusion IDs are package-specific.
    public static func restore(_ checkpoint: Checkpoint) -> NavigationSession? {
        guard checkpoint.version == 1,
              [.planned, .started, .tracking, .deviated, .paused].contains(checkpoint.state),
              let baseline = checkpoint.options.first, baseline.role == .baseline,
              checkpoint.sessionID == baseline.tripID,
              let active = checkpoint.routeHistory.last,
              active.instructions.indices.contains(checkpoint.stepIndex),
              checkpoint.options.contains(where: { $0.path.pathID == checkpoint.selectedPathID }),
              checkpoint.events.last?.to == checkpoint.state,
              (checkpoint.routeHistory + checkpoint.options).allSatisfy({
                  $0.tripID == baseline.tripID && $0.packageChecksum == baseline.packageChecksum && $0.canRestore
              }) else { return nil }

        var session = NavigationSession(id: baseline.tripID, destination: checkpoint.destination,
                                        constraints: checkpoint.constraints, positioning: checkpoint.positioning,
                                        baseline: baseline, indoorPositioningMode: checkpoint.indoorPositioningMode)
        session.destinationPoint = checkpoint.destinationPoint
        session.activeRoute = active
        session.routeHistory = checkpoint.routeHistory
        session.options = checkpoint.options
        session.optionLabels = checkpoint.optionLabels
        session.selectedPathID = checkpoint.selectedPathID
        session.stepIndex = checkpoint.stepIndex
        session.leg = checkpoint.leg
        session.state = checkpoint.state == .planned ? .planned : .started
        session.events = checkpoint.events + [Event(from: checkpoint.state, to: session.state, trigger: .resumed)]
        session.activeRouteBlocked = checkpoint.activeRouteBlocked
        session.spanTravel = checkpoint.spanTravel
        session.arrivalAwaitsDeparture = checkpoint.arrivalAwaitsDeparture
        return session
    }
}

private extension Route {
    var canRestore: Bool {
        let edges = path.halfEdges.indices
        guard !edges.isEmpty, !instructions.isEmpty, !legs.isEmpty,
              path.nodeIDs.count == edges.count + 1,
              path.segmentTimesMS.count == edges.count, path.segmentLengthsMM.count == edges.count,
              geometry.count == edges.count,
              geometry.enumerated().allSatisfy({ $0.offset == $0.element.edgeOccurrence }),
              instructions.allSatisfy({ $0.edgeOccurrences.allSatisfy(edges.contains) }) else { return false }

        var nextEdge = 0
        var nextStep = 0
        for leg in legs {
            guard leg.edgeOccurrences.lowerBound == nextEdge, !leg.edgeOccurrences.isEmpty,
                  leg.edgeOccurrences.upperBound <= edges.count,
                  leg.instructions.lowerBound == nextStep,
                  leg.instructions.upperBound <= instructions.count else { return false }
            nextEdge = leg.edgeOccurrences.upperBound
            nextStep = leg.instructions.upperBound
        }
        return nextEdge == edges.count && nextStep == instructions.count
    }
}
