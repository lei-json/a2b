import Foundation

/// Pure deterministic generator of user-facing route tradeoff explanations (§4.4.4, §4.7.1, §4.8.11, RANK-5).
///
/// Built from fixed templates filled strictly with metric differences against the fastest option:
/// - Time difference rounded to the nearest minute; differences under 30 s read "about the same time".
/// - Outdoor portion: "all indoors" when zero outdoor time, or "N min outside" / "N min less outside".
/// - Floor changes: "1 fewer floor change" / "N fewer floor changes", or "+1 floor change" / "+N floor changes".
/// - Weather reason prefix when options were triggered by weather: fixed prefix for the strongest discomfort term ("Cold today:", "Rain now:", "Hot today:", "Windy:").
///
/// Guaranteed zero free text and zero language model dependencies.
public enum TradeoffExplainer: Sendable {

    /// The 4 fixed discomfort terms defined in §4.7.1 and §4.8.11.
    public enum DiscomfortFactor: String, CaseIterable, Sendable {
        case rain = "Rain now:"
        case cold = "Cold today:"
        case hot = "Hot today:"
        case wind = "Windy:"

        /// Fixed prefix with trailing space for prepending to metric clauses.
        public var prefix: String {
            "\(rawValue) "
        }
    }

    /// Evaluates the strongest weather discomfort term according to §4.7.1.
    ///
    /// The formula computes:
    /// - cold = max(0, min(1, (10 - feelsLike) / 20))
    /// - heat = max(0, min(1, (feelsLike - 27) / 8))
    /// - precip = 0.0 (none), 0.3 (light rain), 0.6 (rain/snow), 0.8 (heavy/mixed)
    /// - wind = max(0, min(0.3, (windMps - 8) / 10))
    ///
    /// Tie-breaking priority: rain > cold > heat > wind.
    public static func strongestDiscomfortTerm(weather: WeatherContext?) -> DiscomfortFactor {
        guard let weather = weather, weather.status != .unavailable else {
            return .cold
        }

        let f = weather.feelsLikeC ?? weather.temperatureC ?? 10.0
        let cold = max(0.0, min(1.0, (10.0 - f) / 20.0))
        let heat = max(0.0, min(1.0, (f - 27.0) / 8.0))

        let precip: Double
        switch (weather.precipKind ?? .none, weather.precipIntensity ?? .none) {
        case (.none, _):
            precip = 0.0
        case (.mixed, _), (_, .heavy):
            precip = 0.8
        case (.rain, .light):
            precip = 0.3
        case (.rain, _), (.snow, _):
            precip = 0.6
        }

        let wind: Double
        if let w = weather.windMps {
            wind = max(0.0, min(0.3, (w - 8.0) / 10.0))
        } else {
            wind = 0.0
        }

        if precip >= cold && precip >= heat && precip >= wind && precip > 0.0 {
            return .rain
        } else if cold >= heat && cold >= wind && cold > 0.0 {
            return .cold
        } else if heat >= wind && heat > 0.0 {
            return .hot
        } else if wind > 0.0 {
            return .wind
        } else {
            return .cold
        }
    }

    /// Fixed reason prefix for weather-triggered options (§4.8.11).
    public static func weatherPrefix(for weather: WeatherContext?) -> String {
        strongestDiscomfortTerm(weather: weather).prefix
    }

    /// A baseline shown alone has nothing to be compared with, so a comparison would only read "about the same time".
    public static func explainLoneBaseline(trigger: RankingTrigger = .none, weather: WeatherContext? = nil,
                                           foundNoAlternatives: Bool = false) -> String {
        let body = foundNoAlternatives ? "Fastest route, no alternatives found" : "Fastest route"
        return trigger == .weather ? "\(weatherPrefix(for: weather))\(body)" : body
    }

    /// Generates a tradeoff explanation matching exact metrics against the fastest route (§4.8.11, RANK-5).
    ///
    /// - Parameters:
    ///   - candidate: The route candidate being explained.
    ///   - fastest: The reference fastest route candidate.
    ///   - trigger: The trigger that prompted alternatives generation.
    ///   - weather: Campus weather context, if available.
    /// - Returns: Fixed template formatted explanation string.
    public static func explain(
        candidate: RouteCandidate,
        fastest: RouteCandidate,
        trigger: RankingTrigger = .none,
        weather: WeatherContext? = nil
    ) -> String {
        explain(
            candidate: candidate,
            fastest: fastest,
            isWeatherTriggered: trigger == .weather,
            weather: weather
        )
    }

    /// Generates a tradeoff explanation matching exact metrics against the fastest route (§4.8.11, RANK-5).
    ///
    /// - Parameters:
    ///   - candidate: The route candidate being explained.
    ///   - fastest: The reference fastest route candidate.
    ///   - isWeatherTriggered: Whether weather triggered the alternatives.
    ///   - weather: Campus weather context, if available.
    /// - Returns: Fixed template formatted explanation string.
    public static func explain(
        candidate: RouteCandidate,
        fastest: RouteCandidate,
        isWeatherTriggered: Bool,
        weather: WeatherContext? = nil
    ) -> String {
        // 1. Time clause (rounded to nearest whole minute; under 30s reads "about the same time")
        let diffSeconds = candidate.timeSeconds - fastest.timeSeconds
        let timeClause: String
        if abs(diffSeconds) < 30.0 {
            timeClause = "about the same time"
        } else if diffSeconds >= 30.0 {
            let minutes = Int(round(diffSeconds / 60.0))
            timeClause = "+\(minutes) min"
        } else {
            let minutes = Int(round(-diffSeconds / 60.0))
            timeClause = "-\(minutes) min"
        }

        // 2. Outdoor clause ("all indoors", "N min outside", "N min less outside")
        let outdoorClause: String?
        if candidate.outdoorTimeSeconds == 0.0 {
            outdoorClause = "all indoors"
        } else {
            let diffOutdoor = candidate.outdoorTimeSeconds - fastest.outdoorTimeSeconds
            if fastest.outdoorTimeSeconds == 0.0 {
                let minutes = Int(round(candidate.outdoorTimeSeconds / 60.0))
                outdoorClause = minutes > 0 ? "\(minutes) min outside" : nil
            } else if diffOutdoor >= 30.0 {
                let minutes = Int(round(diffOutdoor / 60.0))
                outdoorClause = "\(minutes) min outside"
            } else if diffOutdoor <= -30.0 {
                let minutes = Int(round(-diffOutdoor / 60.0))
                outdoorClause = "\(minutes) min less outside"
            } else {
                outdoorClause = nil
            }
        }

        // 3. Floor changes clause ("1 fewer floor change", "+1 floor change")
        let floorDiff = candidate.floorChanges - fastest.floorChanges
        let floorClause: String?
        if floorDiff < 0 {
            let count = -floorDiff
            floorClause = count == 1 ? "1 fewer floor change" : "\(count) fewer floor changes"
        } else if floorDiff > 0 {
            let count = floorDiff
            floorClause = count == 1 ? "+1 floor change" : "+\(count) floor changes"
        } else {
            floorClause = nil
        }

        // 4. Assemble clauses
        var clauses: [String] = [timeClause]
        if let outdoor = outdoorClause {
            clauses.append(outdoor)
        }
        if let floor = floorClause {
            clauses.append(floor)
        }
        let body = clauses.joined(separator: ", ")

        // 5. Prepend weather prefix if triggered by weather
        if isWeatherTriggered {
            let prefix = weatherPrefix(for: weather)
            return "\(prefix)\(body)"
        } else {
            return body
        }
    }
}
