import Foundation
import RouteFinder
import Testing

private struct LabeledRequest: Decodable {
    struct Fields: Decodable {
        let preset: Preset
        let maxExtraMinutes: Int?
        let outdoorTolerance: OutdoorTolerance?
        let fewerFloorChanges: Bool?

        var preference: Preference {
            Preference(preset: preset, maxExtraMinutes: maxExtraMinutes, outdoorTolerance: outdoorTolerance,
                       fewerFloorChanges: fewerFloorChanges ?? false, source: .typed)
        }
    }

    let text: String
    let current: Fields?
    let expected: Fields?
}

private func labeledRequests() throws -> [LabeledRequest] {
    let url = try #require(Bundle.module.url(forResource: "preference-requests", withExtension: "json"))
    return try JSONDecoder().decode([LabeledRequest].self, from: Data(contentsOf: url))
}

@Test func preferenceEvaluationCorpusIncludesBothDecisions() throws {
    let cases = try labeledRequests()
    #expect(cases.count >= 60)
    #expect(Set(cases.map(\.text)).count == cases.count)
    #expect(cases.allSatisfy { (1...200).contains($0.text.count) })
    #expect(cases.contains { $0.expected == nil })
    #expect(cases.contains { $0.expected != nil })
}

private let evaluationEndpoint = ProcessInfo.processInfo.environment["A2B_PREFERENCE_EVAL_URL"]

private func waitBetweenEvaluationRequests() async throws {
    let delay = UInt64.random(in: 3_500_000_000...4_500_000_000)
    try await Task.sleep(nanoseconds: delay)
}

private struct PreferenceEvaluationReport: Codable {
    struct Prediction: Codable {
        let preference: Preference?
    }

    let endpoint: URL
    let promptVersion: Int
    var predictions: [String: Prediction] = [:]

    func pending(_ cases: [LabeledRequest], limit: Int) -> ArraySlice<LabeledRequest> {
        cases.filter { predictions[$0.text] == nil }.prefix(limit)
    }
}

@Test func preferenceEvaluationRecordsAnIgnoreAsCompletedAfterReload() throws {
    let cases = try labeledRequests()
    let first = try #require(cases.first)
    let endpoint = try #require(URL(string: "https://a2b.example/interpret"))
    var report = PreferenceEvaluationReport(endpoint: endpoint, promptVersion: PreferenceRequest.promptVersion)
    report.predictions[first.text] = .init(preference: nil)
    let reloaded = try JSONDecoder().decode(PreferenceEvaluationReport.self, from: JSONEncoder().encode(report))

    #expect(reloaded.predictions[first.text] != nil)
    #expect(reloaded.pending(cases, limit: 3).map(\.text) == Array(cases.dropFirst().prefix(3)).map(\.text))
}

@Test(.enabled(if: evaluationEndpoint != nil))
func livePreferenceProxyEvaluation() async throws {
    let url = try #require(evaluationEndpoint.flatMap { URL(string: $0) })
    let interpreter = try #require(PreferenceInterpreter(proxyURL: url))
    let cases = try labeledRequests()
    let environment = ProcessInfo.processInfo.environment
    let reportURL = environment["A2B_PREFERENCE_EVAL_REPORT"].map { URL(fileURLWithPath: $0) }
    let limit = try #require(Int(environment["A2B_PREFERENCE_EVAL_LIMIT"] ?? String(cases.count)))
    try #require(limit > 0)
    try #require(reportURL != nil || limit >= cases.count, "A partial run needs a report path.")
    let promptVersion = PreferenceRequest.promptVersion
    var report = PreferenceEvaluationReport(endpoint: url, promptVersion: promptVersion)
    if let reportURL, FileManager.default.fileExists(atPath: reportURL.path) {
        report = try JSONDecoder().decode(PreferenceEvaluationReport.self, from: Data(contentsOf: reportURL))
        try #require(report.endpoint == url && report.promptVersion == promptVersion)
    }
    var hasSentRequest = false
    for labeled in report.pending(cases, limit: limit) {
        if hasSentRequest { try await waitBetweenEvaluationRequests() }
        let actual = await interpreter.interpret(labeled.text, current: labeled.current?.preference)
        report.predictions[labeled.text] = .init(preference: actual)
        if let reportURL {
            try JSONEncoder().encode(report).write(to: reportURL, options: .atomic)
        }
        hasSentRequest = true
    }
    let evaluated = cases.count { report.predictions[$0.text] != nil }
    guard evaluated == cases.count else {
        print("Recorded \(evaluated)/\(cases.count) requests. Run again with the same report to continue.")
        return
    }
    let applyCount = cases.count { $0.expected != nil }
    try #require(applyCount > 0)

    var matchingPresets = 0
    var matchingDecisions = 0
    var matchingPreferences = 0
    for labeled in cases {
        let actual = report.predictions[labeled.text]?.preference
        if let expected = labeled.expected, actual?.preset == expected.preset { matchingPresets += 1 }
        if (actual == nil) == (labeled.expected == nil) { matchingDecisions += 1 }
        if actual == labeled.expected?.preference { matchingPreferences += 1 }
    }
    print("Preset \(matchingPresets)/\(applyCount), decision \(matchingDecisions)/\(cases.count), exact preference \(matchingPreferences)/\(cases.count)")
    print("Card accuracy targets are proposed and informational for MVP; they do not fail this test.")
}
