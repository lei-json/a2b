import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RouteFinder
import Testing

@Test func preferenceProxyPostsOnlyTheInputAndRankingFields() async throws {
    let session = proxyTestSession()
    defer { session.invalidateAndCancel() }
    let url = try #require(URL(string: "https://a2b.example/interpret"))
    let interpreter = try #require(PreferenceInterpreter(proxyURL: url, session: session))
    let current = Preference(preset: .balanced, maxExtraMinutes: 5, rawText: "private earlier input")

    let result = await interpreter.interpret("Stay indoors", current: current)
    #expect(result?.preset == .stayIndoors)
    #expect(result?.scope == .thisTrip)
}

@Test func preferenceProxyIgnoresErrorsAndRequiresHTTPS() async throws {
    let session = proxyTestSession()
    defer { session.invalidateAndCancel() }
    let insecure = try #require(URL(string: "http://a2b.example/interpret"))
    #expect(PreferenceInterpreter(proxyURL: insecure, session: session) == nil)

    let failure = try #require(URL(string: "https://a2b.example/failure"))
    let interpreter = try #require(PreferenceInterpreter(proxyURL: failure, session: session))
    let result = await interpreter.interpret("Stay indoors", current: nil)
    #expect(result == nil)
}

private func proxyTestSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PreferenceProxyTestProtocol.self]
    return URLSession(configuration: config)
}

private final class PreferenceProxyTestProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "a2b.example" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let status = url.path == "/interpret" ? 200 : 503
        if status == 200 {
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(request.value(forHTTPHeaderField: "X-A2B-Prompt-Version") == String(PreferenceRequest.promptVersion))
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let fields = body?["current"] as? [String: Any]
            #expect(Set(body?.keys.map { $0 } ?? []) == ["text", "current"])
            #expect(body?["text"] as? String == "Stay indoors")
            #expect(Set(fields?.keys.map { $0 } ?? []) == ["preset", "max_extra_minutes", "fewer_floor_changes"])
            #expect(fields?["preset"] as? String == "balanced")
            #expect(fields?["max_extra_minutes"] as? Int == 5)
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"preset":"stay_indoors"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
