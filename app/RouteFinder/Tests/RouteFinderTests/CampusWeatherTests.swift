import Foundation
import Synchronization
import Testing
@testable import RouteFinder

private let observationTime = Date(timeIntervalSince1970: 1_800_000_000)

private func observation(
    _ temperature: Double, precipitation: WeatherContext.PrecipKind = .none,
    intensity: WeatherContext.PrecipIntensity? = nil, wind: Double? = nil
) -> WeatherObservation {
    WeatherObservation(
        observedAt: observationTime, temperatureC: temperature,
        precipKind: precipitation, precipIntensity: intensity, windMps: wind, provider: "test"
    )
}

@Test func weatherDiscomfortIncreasesWithColdHeatPrecipitationAndWind() {
    let cold = [10.0, 0, -10].map { observation($0).context(at: observationTime).discomfort }
    let hot = [27.0, 31, 35].map { observation($0).context(at: observationTime).discomfort }
    let rain = [WeatherContext.PrecipIntensity.light, .moderate, .heavy].map {
        observation(15, precipitation: .rain, intensity: $0).context(at: observationTime).discomfort
    }
    let wind = [8.0, 10, 30].map {
        observation(15, wind: $0).context(at: observationTime).discomfort
    }
    #expect(cold == [0, 0.5, 1])
    #expect(hot == [0, 0.5, 1])
    #expect(rain == [0.3, 0.6, 0.8])
    #expect(wind == [0, 0.2, 0.3])
    #expect(observation(0, precipitation: .snow, wind: 30).context(at: observationTime).discomfort == 1)
}

@Test func weatherFreshnessUsesTheObservationTimestamp() {
    let conditions = observation(0)
    #expect(conditions.context(at: observationTime.addingTimeInterval(30 * 60)).status == .fresh)
    #expect(conditions.context(at: observationTime.addingTimeInterval(30 * 60 + 1)).status == .stale)
    #expect(conditions.context(at: observationTime.addingTimeInterval(90 * 60)).status == .stale)
    #expect(conditions.context(at: observationTime.addingTimeInterval(90 * 60 + 1)) == .unavailable)
    #expect(conditions.context(at: observationTime.addingTimeInterval(-1)) == .unavailable)
    #expect(observation(.nan).context(at: observationTime) == .unavailable)
}

private final class WeatherClock: Sendable {
    private let current = Mutex(observationTime)

    func now() -> Date { current.withLock { $0 } }

    func advance(by seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

private actor WeatherRequests {
    private(set) var count = 0

    func read(latitude: Double, longitude: Double) -> WeatherObservation {
        count += 1
        #expect(latitude == 42.293)
        #expect(longitude == -83.715)
        return observation(0)
    }
}

@Test func weatherCachesForFifteenMinutesAndReusesTheCampusPoint() async {
    let clock = WeatherClock()
    let requests = WeatherRequests()
    let provider = WeatherProvider { latitude, longitude in
        await requests.read(latitude: latitude, longitude: longitude)
    }
    let weather = CampusWeather(provider: provider, now: { clock.now() }, timeout: .seconds(3))
    #expect(await weather.cachedReading() == nil)
    async let first = weather.reading()
    async let concurrent = weather.reading()
    let readings = await [first, concurrent]
    #expect(readings.map(\.discomfort) == [0.5, 0.5])
    #expect(await requests.count == 1)

    clock.advance(by: 15 * 60 - 1)
    #expect(await weather.cachedReading()?.status == .fresh)
    #expect(await weather.reading().status == .fresh)
    #expect(await requests.count == 1)

    clock.advance(by: 1)
    #expect(await weather.cachedReading() == nil)
    #expect(await weather.reading().status == .fresh)
    #expect(await requests.count == 2)
}

@Test func weatherProviderFailureAndTimeoutBecomeUnavailable() async {
    struct ProviderFailure: Error {}
    let failed = CampusWeather(provider: WeatherProvider { _, _ in throw ProviderFailure() })
    #expect(await failed.reading() == .unavailable)

    let slow = CampusWeather(
        provider: WeatherProvider { _, _ in
            await Task.detached {
                try? await Task.sleep(for: .milliseconds(300))
                return observation(0)
            }.value
        },
        now: { observationTime },
        timeout: .milliseconds(10)
    )
    #expect(await slow.reading() == .unavailable)
    #expect(await slow.cachedReading() == nil)
}
