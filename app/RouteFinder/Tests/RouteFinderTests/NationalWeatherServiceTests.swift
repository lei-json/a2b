import Foundation
import Testing
@testable import RouteFinder

@Test func nwsObservationUsesStationTimeAndConvertsWindSpeed() throws {
    let report = try decodeNWSObservation(Data("""
        {"properties":{
          "timestamp":"2026-12-05T21:34:00+00:00",
          "temperature":{"unitCode":"wmoUnit:degC","value":7.8},
          "windChill":{"unitCode":"wmoUnit:degC","value":5.5},
          "heatIndex":{"unitCode":"wmoUnit:degC","value":null},
          "windSpeed":{"unitCode":"wmoUnit:km_h-1","value":12.96},
          "presentWeather":[{"weather":"rain","inVicinity":true}]
        }}
        """.utf8))

    #expect(report.observedAt == (try Date("2026-12-05T21:34:00Z", strategy: .iso8601)))
    #expect(report.temperatureC == 7.8)
    #expect(report.feelsLikeC == 5.5)
    #expect(abs((report.windMps ?? 0) - 3.6) < 0.001)
    #expect(report.precipKind == .none)
    #expect(report.context(at: report.observedAt.addingTimeInterval(52 * 60)).status == .stale)
}

@Test func nwsObservationRecognizesMixedPrecipitationAndKeepsTheStrongestIntensity() throws {
    let report = try decodeNWSObservation(Data("""
        {"properties":{
          "timestamp":"2026-12-05T21:34:00+00:00",
          "temperature":{"unitCode":"wmoUnit:degC","value":1},
          "presentWeather":[
            {"weather":"rain","intensity":"heavy"},
            {"weather":"snow","intensity":"light"},
            {"weather":"fog"}
          ]
        }}
        """.utf8))

    #expect(report.precipKind == .mixed)
    #expect(report.precipIntensity == .heavy)
    #expect(report.context(at: report.observedAt).discomfort == 1)
}

@Test func nwsObservationWithoutTemperatureIsUnusable() {
    let data = Data("""
        {"properties":{
          "timestamp":"2026-12-05T21:34:00+00:00",
          "temperature":{"unitCode":"wmoUnit:degC","value":null}
        }}
        """.utf8)
    #expect(throws: URLError(.cannotDecodeContentData)) { try decodeNWSObservation(data) }
}
