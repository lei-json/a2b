import Foundation

/// Current campus weather reading used for route ranking (§4.4.4, §4.7.1, WX-1–3).
public struct WeatherContext: Codable, Equatable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable {
        case fresh
        case stale
        case unavailable
    }

    public enum PrecipKind: String, Codable, CaseIterable, Sendable {
        case none
        case rain
        case snow
        case mixed
    }

    public enum PrecipIntensity: String, Codable, CaseIterable, Sendable {
        case none
        case light
        case moderate
        case heavy
    }

    public let status: Status
    public let observedAt: Date?
    public let temperatureC: Double?
    public let feelsLikeC: Double?
    public let precipKind: PrecipKind?
    public let precipIntensity: PrecipIntensity?
    public let windMps: Double?
    public let discomfort: Double
    public let provider: String

    public init(
        status: Status,
        observedAt: Date? = nil,
        temperatureC: Double? = nil,
        feelsLikeC: Double? = nil,
        precipKind: PrecipKind? = nil,
        precipIntensity: PrecipIntensity? = nil,
        windMps: Double? = nil,
        discomfort: Double = 0.0,
        provider: String = "default"
    ) {
        self.status = status
        self.observedAt = status == .unavailable ? nil : observedAt
        self.temperatureC = temperatureC
        self.feelsLikeC = feelsLikeC
        self.precipKind = precipKind
        self.precipIntensity = precipIntensity
        self.windMps = windMps
        // Discomfort is strictly 0 when weather is unavailable (§4.4.4, §4.8.11)
        self.discomfort = status == .unavailable ? 0.0 : max(0.0, min(1.0, discomfort))
        self.provider = provider
    }

    /// Standard unavailable weather fallback.
    public static let unavailable = WeatherContext(status: .unavailable, discomfort: 0.0, provider: "none")
}
