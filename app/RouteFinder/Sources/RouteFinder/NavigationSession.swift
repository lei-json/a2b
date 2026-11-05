import Foundation

/// The navigation lifecycle, isolated from UI and platform location APIs.
public struct NavigationSession: Sendable {
    public enum State: String, Sendable, CaseIterable {
        case planned, started, tracking, deviated, rerouting, paused, arrived, ended
    }

    public enum Leg: Sendable, Equatable {
        case outdoor(positioningEnabled: Bool)
        case indoor(positioningEnabled: Bool)
    }

    public enum IndoorPositioningMode: Sendable {
        case manual, suggest, automatic
    }

    public struct ArrivalResult: Sendable, Equatable {
        public let sessionID: UUID
        public let destination: ResolvedEndpoint
    }

    public enum Trigger: String, Sendable {
        case plan, selectOption, go, gpsAccurate, indoorPositionConfident
        case stepAdvanced, legEnded, offRouteConfirmed, backOnRoute, rerouteRequested
        case rerouteSucceeded, rerouteFailed, appSuspended, resumed, arrivalRule
        case userArrived, arrivalScreenDismissed, cancelled
    }

    public struct Event: Sendable, Equatable {
        public let from: State
        public let to: State
        public let trigger: Trigger
    }

    public enum SessionError: Error, Equatable {
        case invalidTransition(State, State)
        case invalidOperation
        case unknownOption
        case inaccurateFix
    }

    /// Retains the IOPE-1 request; coordinate requests can differ from the routed endpoint.
    public let destination: ResolvedEndpoint
    public let destinationPoint: MapPoint
    public var indoorPositioningMode: IndoorPositioningMode
    public private(set) var arrivalResult: ArrivalResult?
    private var arrivalStartedAt: TimeInterval?
    private var lastGPSAt: TimeInterval?

    public let id: UUID
    public private(set) var state: State = .planned
    public private(set) var leg: Leg
    public private(set) var routeID: String
    public private(set) var routeHistory: [String]
    public private(set) var stepIndex = 0
    public private(set) var events: [Event] = []
    public private(set) var rerouteHold = false
    private let options: Set<String>
    private var pausedState: State?

    /// Planning takes routingDestination from the planned RoutePath.destinationPoint, without snapping again.
    public init(id: UUID = UUID(), baselineRouteID: String, options: Set<String> = [], firstLeg: Leg,
                destination: ResolvedEndpoint, routingDestination: MapPoint,
                indoorPositioningMode: IndoorPositioningMode = .manual) throws {
        guard routingDestination.x.isFinite, routingDestination.y.isFinite else {
            throw SessionError.invalidOperation
        }
        self.destination = destination
        destinationPoint = routingDestination
        self.indoorPositioningMode = indoorPositioningMode
        self.id = id
        routeID = baselineRouteID
        routeHistory = [baselineRouteID]
        self.options = options.union([baselineRouteID])
        leg = firstLeg
        events = [Event(from: .planned, to: .planned, trigger: .plan)]
    }

    public var positioningRuns: Bool {
        guard [.started, .tracking, .deviated, .rerouting].contains(state) else { return false }
        return legRequiresPositioning
    }

    public mutating func selectOption(_ option: String) throws {
        guard state == .planned else { throw SessionError.invalidOperation }
        guard options.contains(option) else { throw SessionError.unknownOption }
        routeID = option
        routeHistory.append(option)
        events.append(Event(from: state, to: state, trigger: .selectOption))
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

    /// Manual guidance advances steps while remaining in `started` until the leg ends.
    public mutating func advanceStep() throws {
        guard state == .started, !legRequiresPositioning else {
            throw SessionError.invalidOperation
        }
        stepIndex += 1
        events.append(Event(from: state, to: state, trigger: .stepAdvanced))
    }

    public mutating func advanceLeg(to next: Leg) throws {
        guard [.started, .tracking].contains(state) else { throw SessionError.invalidOperation }
        leg = next
        stepIndex = 0
        try move(to: .started, trigger: .legEnded)
    }

    public mutating func reportOffRoute() throws {
        guard legRequiresPositioning else {
            throw SessionError.invalidOperation
        }
        try move(to: .deviated, trigger: .offRouteConfirmed)
    }

    public mutating func reportBackOnRoute() throws {
        guard state == .deviated else { throw SessionError.invalidOperation }
        rerouteHold = false
        try move(to: .tracking, trigger: .backOnRoute)
    }

    public mutating func requestReroute() throws { try move(to: .rerouting, trigger: .rerouteRequested) }

    public mutating func rerouteSucceeded(routeID: String, firstLeg: Leg) throws {
        guard state == .rerouting else { throw SessionError.invalidOperation }
        self.routeID = routeID
        routeHistory.append(routeID)
        leg = firstLeg
        rerouteHold = false
        try move(to: legRequiresPositioning ? .tracking : .started, trigger: .rerouteSucceeded)
    }

    public mutating func rerouteFailed() throws {
        guard state == .rerouting else { throw SessionError.invalidOperation }
        rerouteHold = true
        try move(to: legRequiresPositioning ? .tracking : .started, trigger: .rerouteFailed)
    }

    public mutating func pause() throws {
        guard [.started, .tracking, .deviated, .rerouting].contains(state) else {
            throw SessionError.invalidOperation
        }
        resetArrivalCountdown()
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

    /// LOC-A2 owns the indoor evidence; suggest mode must never end a trip automatically.
    public mutating func indoorArrivalSignal() throws {
        guard destination.type == .indoorRoom, indoorPositioningMode == .automatic,
              state != .paused else { return }
        try acceptArrival(trigger: .arrivalRule)
    }

    /// Times use the same monotonic clock; missing samples cannot count as evidence of remaining nearby.
    public mutating func arrivalGPS(point: MapPoint?, accuracyM: Double, sampledAt: TimeInterval,
                                    receivedAt: TimeInterval) throws {
        guard destination.type == .outdoorPoint,
              [.started, .tracking, .deviated, .rerouting].contains(state) else { return }
        guard let point, point.x.isFinite, point.y.isFinite,
              accuracyM.isFinite, (0...20).contains(accuracyM),
              sampledAt.isFinite, receivedAt.isFinite,
              (0...2).contains(receivedAt - sampledAt),
              lastGPSAt.map({ sampledAt > $0 }) ?? true,
              hypot(point.x - destinationPoint.x, point.y - destinationPoint.y) <= 15 else {
            resetArrivalCountdown()
            return
        }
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

    public mutating func finishArrival() throws { try move(to: .ended, trigger: .arrivalScreenDismissed) }
    public mutating func cancel() throws { try move(to: .ended, trigger: .cancelled) }

    private var legRequiresPositioning: Bool {
        switch leg {
        case .outdoor(let enabled): enabled
        case .indoor(let enabled): enabled
        }
    }

    private mutating func move(to next: State, trigger: Trigger) throws {
        let allowed: Bool = switch (state, next) {
        case (.planned, .started), (.planned, .ended),
             (.started, .tracking), (.started, .rerouting), (.started, .arrived), (.started, .paused), (.started, .started),
             (.tracking, .started), (.tracking, .deviated), (.tracking, .rerouting), (.tracking, .paused), (.tracking, .arrived),
             (.deviated, .tracking), (.deviated, .rerouting), (.deviated, .paused), (.deviated, .arrived),
             (.rerouting, .tracking), (.rerouting, .started), (.rerouting, .paused), (.rerouting, .arrived),
             (.paused, .started), (.paused, .tracking), (.paused, .deviated), (.paused, .rerouting), (.paused, .ended), (.paused, .arrived),
             (.arrived, .ended): true
        default: false
        }
        guard allowed else { throw SessionError.invalidTransition(state, next) }
        let previous = state
        state = next
        events.append(Event(from: previous, to: next, trigger: trigger))
    }
}
