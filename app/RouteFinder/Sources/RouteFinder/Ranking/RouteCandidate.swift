import Foundation

/// Lightweight route representation consumed by the ranking engine.
public struct RouteCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let timeSeconds: Double
    public let outdoorTimeSeconds: Double
    public let floorChanges: Int
    public let stairFloors: Int
    public let isBus: Bool
    public let isBaseline: Bool

    public init(
        id: String,
        timeSeconds: Double,
        outdoorTimeSeconds: Double,
        floorChanges: Int = 0,
        stairFloors: Int = 0,
        isBus: Bool = false,
        isBaseline: Bool = false
    ) {
        self.id = id
        self.timeSeconds = timeSeconds
        self.outdoorTimeSeconds = outdoorTimeSeconds
        self.floorChanges = floorChanges
        self.stairFloors = stairFloors
        self.isBus = isBus
        self.isBaseline = isBaseline
    }

    /// Validates that all candidate metrics are finite non-negative values.
    public var isValid: Bool {
        timeSeconds.isFinite && timeSeconds >= 0.0 &&
        outdoorTimeSeconds.isFinite && outdoorTimeSeconds >= 0.0 &&
        floorChanges >= 0 && stairFloors >= 0
    }

    /// Convenience initializer mapping from a RoutePath (§4.4.2).
    public init(
        path: RoutePath,
        isBaseline: Bool = false,
        outdoorTimeSeconds: Double? = nil,
        floorChanges: Int? = nil,
        stairFloors: Int? = nil,
        isBus: Bool = false
    ) {
        self.init(
            id: path.pathID,
            timeSeconds: max(0.0, Double(path.costMS) / 1000.0),
            outdoorTimeSeconds: max(0.0, outdoorTimeSeconds ?? (Double(path.metrics.outdoorTimeMS) / 1000.0)),
            floorChanges: max(0, floorChanges ?? path.metrics.floorChanges),
            stairFloors: max(0, stairFloors ?? path.metrics.stairs),
            isBus: isBus,
            isBaseline: isBaseline
        )
    }
}

/// Status of the ranking process (§4.4.4).
public enum RankingStatus: String, Codable, Sendable {
    case ranked
    case baselineOnly = "baseline_only"
}

/// Reason alternatives were triggered (§4.4.4).
public enum RankingTrigger: String, Codable, Sendable {
    case preference
    case weather
    case none
}

/// An individual ranked option in the result (§4.4.4).
public struct RankedOption: Codable, Equatable, Sendable {
    public let routeId: String
    public let score: Double
    public let isBaseline: Bool
    public let explanation: String?
    public let labels: [String]

    public init(
        routeId: String,
        score: Double,
        isBaseline: Bool,
        explanation: String? = nil,
        labels: [String] = []
    ) {
        self.routeId = routeId
        self.score = score
        self.isBaseline = isBaseline
        self.explanation = explanation
        self.labels = labels
    }
}

/// The final outcome of route ranking (§4.4.4, §4.6.5).
public struct RankedResult: Codable, Equatable, Sendable {
    public let tripId: String
    public let baselineRouteId: String
    public let status: RankingStatus
    public let fallbackReason: String?
    public let options: [RankedOption]
    public let trigger: RankingTrigger
    public let preferenceUsed: Preference?
    public let weatherUsed: WeatherContext?

    public init(
        tripId: String,
        baselineRouteId: String,
        status: RankingStatus,
        fallbackReason: String? = nil,
        options: [RankedOption],
        trigger: RankingTrigger,
        preferenceUsed: Preference? = nil,
        weatherUsed: WeatherContext? = nil
    ) {
        self.tripId = tripId
        self.baselineRouteId = baselineRouteId
        self.status = status
        self.fallbackReason = fallbackReason
        self.options = options
        self.trigger = trigger
        self.preferenceUsed = preferenceUsed
        self.weatherUsed = weatherUsed
    }
}
