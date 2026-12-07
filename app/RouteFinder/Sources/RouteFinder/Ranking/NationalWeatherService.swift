import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension WeatherProvider {
    /// KARB is the Ann Arbor airport station. Campus coverage is fixed, so station discovery needn't run on a phone.
    public static let annArborNWS = WeatherProvider { _, _ in
        let url = URL(string: "https://api.weather.gov/stations/KARB/observations/latest")!
        var request = URLRequest(url: url)
        request.setValue("A2B (https://github.com/lei-json/a2b)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/geo+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try decodeNWSObservation(data)
    }
}

func decodeNWSObservation(_ data: Data) throws -> WeatherObservation {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let report = try decoder.decode(NWSReport.self, from: data).properties
    guard let temperature = report.temperature?.celsius else {
        throw URLError(.cannotDecodeContentData)
    }

    var precipitation = WeatherContext.PrecipKind.none
    var intensity: WeatherContext.PrecipIntensity?
    for weather in report.presentWeather ?? [] where weather.inVicinity != true {
        let kind: WeatherContext.PrecipKind
        switch weather.weather {
        case "rain", "drizzle": kind = weather.modifier == "freezing" ? .mixed : .rain
        case "snow", "snow_grains", "ice_crystals": kind = .snow
        case "ice_pellets", "snow_pellets", "hail": kind = .mixed
        default: continue
        }
        precipitation = precipitation == .none || precipitation == kind ? kind : .mixed
        if weather.intensity == "heavy" {
            intensity = .heavy
        } else if intensity != .heavy {
            intensity = weather.intensity == "light" && intensity != .moderate ? .light : .moderate
        }
    }

    return WeatherObservation(
        observedAt: report.timestamp,
        temperatureC: temperature,
        precipKind: precipitation,
        feelsLikeC: report.windChill?.celsius ?? report.heatIndex?.celsius,
        precipIntensity: intensity,
        windMps: report.windSpeed?.metresPerSecond,
        provider: "NWS"
    )
}

private struct NWSReport: Decodable {
    struct Properties: Decodable {
        let timestamp: Date
        let temperature: Quantity?
        let windChill: Quantity?
        let heatIndex: Quantity?
        let windSpeed: Quantity?
        let presentWeather: [Phenomenon]?
    }

    struct Quantity: Decodable {
        let unitCode: String
        let value: Double?

        var celsius: Double? { unitCode == "wmoUnit:degC" ? value : nil }

        var metresPerSecond: Double? {
            guard let value, value >= 0 else { return nil }
            switch unitCode {
            case "wmoUnit:km_h-1": return value / 3.6
            case "wmoUnit:m_s-1": return value
            default: return nil
            }
        }
    }

    struct Phenomenon: Decodable {
        let weather: String?
        let intensity: String?
        let modifier: String?
        let inVicinity: Bool?
    }

    let properties: Properties
}
