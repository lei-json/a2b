import Foundation

/// Current conditions normalized by the provider to Celsius and metres per second.
public struct WeatherObservation: Sendable {
    public let observedAt: Date
    public let temperatureC: Double
    public let precipKind: WeatherContext.PrecipKind
    public let feelsLikeC: Double?
    public let precipIntensity: WeatherContext.PrecipIntensity?
    public let windMps: Double?
    public let provider: String

    public init(
        observedAt: Date,
        temperatureC: Double,
        precipKind: WeatherContext.PrecipKind,
        feelsLikeC: Double? = nil,
        precipIntensity: WeatherContext.PrecipIntensity? = nil,
        windMps: Double? = nil,
        provider: String
    ) {
        self.observedAt = observedAt
        self.temperatureC = temperatureC
        self.precipKind = precipKind
        self.feelsLikeC = feelsLikeC
        self.precipIntensity = precipIntensity
        self.windMps = windMps
        self.provider = provider
    }

    func context(at now: Date) -> WeatherContext {
        let age = now.timeIntervalSince(observedAt)
        guard (0...90 * 60).contains(age), temperatureC.isFinite else { return .unavailable }

        let feelsLike = feelsLikeC.flatMap { $0.isFinite ? $0 : nil }
        let wind = windMps.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let terms = WeatherDiscomfort(
            feelsLikeC: feelsLike ?? temperatureC, precipitation: precipKind, intensity: precipIntensity, windMps: wind
        )
        return WeatherContext(
            status: age <= 30 * 60 ? .fresh : .stale,
            observedAt: observedAt,
            temperatureC: temperatureC,
            feelsLikeC: feelsLike,
            precipKind: precipKind,
            precipIntensity: precipIntensity,
            windMps: wind,
            discomfort: terms.total,
            provider: provider
        )
    }
}

public struct WeatherProvider: Sendable {
    let fetch: @Sendable (_ latitude: Double, _ longitude: Double) async throws -> WeatherObservation

    public init(fetch: @escaping @Sendable (_ latitude: Double, _ longitude: Double) async throws -> WeatherObservation) {
        self.fetch = fetch
    }

    public static func fixed(_ observation: WeatherObservation) -> WeatherProvider {
        WeatherProvider { _, _ in observation }
    }
}

public actor CampusWeather {
    private let provider: WeatherProvider
    private let now: @Sendable () -> Date
    private let timeout: Duration
    private var cached: (observation: WeatherObservation, fetchedAt: Date)?
    private var refresh: Task<WeatherContext, Never>?

    public init(provider: WeatherProvider) {
        self.provider = provider
        self.now = { .now }
        self.timeout = .seconds(3)
    }

    init(provider: WeatherProvider, now: @escaping @Sendable () -> Date, timeout: Duration) {
        self.provider = provider
        self.now = now
        self.timeout = timeout
    }

    /// A cache usable without waiting on a network request. Freshness comes from the observation time.
    public func cachedReading() -> WeatherContext? {
        let time = now()
        guard let cached, (0..<15 * 60).contains(time.timeIntervalSince(cached.fetchedAt)) else { return nil }
        let reading = cached.observation.context(at: time)
        return reading.status == .unavailable ? nil : reading
    }

    public func reading() async -> WeatherContext {
        if let cached = cachedReading() { return cached }
        if let refresh { return await refresh.value }

        let task = Task { await refreshReading() }
        refresh = task
        return await task.value
    }

    private func refreshReading() async -> WeatherContext {
        defer { refresh = nil }
        let observation = await providerResponse(within: timeout) { [provider] in
            try await provider.fetch(42.293, -83.715)
        }
        guard let observation else { return .unavailable }
        let fetchedAt = now()
        let reading = observation.context(at: fetchedAt)
        if reading.status != .unavailable {
            cached = (observation, fetchedAt)
        }
        return reading
    }
}

struct WeatherDiscomfort {
    let cold: Double
    let heat: Double
    let precipitation: Double
    let wind: Double

    init(
        feelsLikeC: Double, precipitation: WeatherContext.PrecipKind,
        intensity: WeatherContext.PrecipIntensity?, windMps: Double?
    ) {
        cold = max(0, min(1, (10 - feelsLikeC) / 20))
        heat = max(0, min(1, (feelsLikeC - 27) / 8))
        switch (precipitation, intensity ?? .none) {
        case (.none, _): self.precipitation = 0
        case (.mixed, _), (_, .heavy): self.precipitation = 0.8
        case (.rain, .light): self.precipitation = 0.3
        case (.rain, _), (.snow, _): self.precipitation = 0.6
        }

        wind = max(0, min(0.3, ((windMps ?? 0) - 8) / 10))
    }

    var total: Double { min(1, max(cold, heat) + precipitation + wind) }
}
