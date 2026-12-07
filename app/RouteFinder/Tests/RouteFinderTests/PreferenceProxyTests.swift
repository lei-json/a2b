import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RouteFinder
import Testing

@Test func preferenceProxyAppendsInterpretToTheBaseURLAndPostsOnlyTheInputAndRankingFields() async throws {
    let session = proxyTestSession()
    defer { session.invalidateAndCancel() }
    let url = try #require(URL(string: "https://a2b.example"))
    let interpreter = try #require(PreferenceInterpreter(proxyURL: url, session: session))
    let current = Preference(preset: .balanced, maxExtraMinutes: 5, rawText: "private earlier input")

    let result = await interpreter.interpret("Stay indoors", current: current)
    #expect(result?.preset == .stayIndoors)
    #expect(result?.scope == .thisTrip)

    let request = try #require(PreferenceProxyTestCapture.shared.take(path: "/interpret"))
    #expect(request.method == "POST")
    #expect(request.contentType == "application/json")
    #expect(request.promptVersion == String(PreferenceRequest.promptVersion))
    #expect(request.authorization == nil)
    #expect(request.timeoutInterval == PreferenceProxySession.requestTimeout)

    let body = try #require(request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
    let fields = try #require(body["current"] as? [String: Any])
    #expect(Set(body.keys) == ["text", "current"])
    #expect(body["text"] as? String == "Stay indoors")
    #expect(Set(fields.keys) == ["preset", "max_extra_minutes", "fewer_floor_changes"])
    #expect(fields["preset"] as? String == "balanced")
    #expect(fields["max_extra_minutes"] as? Int == 5)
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

private struct CapturedPreferenceRequest: Sendable {
    let method: String?
    let contentType: String?
    let promptVersion: String?
    let authorization: String?
    let timeoutInterval: TimeInterval
    let body: Data?
}

private final class PreferenceProxyTestCapture: @unchecked Sendable {
    static let shared = PreferenceProxyTestCapture()

    private let lock = NSLock()
    private var requests: [String: CapturedPreferenceRequest] = [:]

    func record(_ request: URLRequest, path: String) {
        lock.lock()
        defer { lock.unlock() }
        requests[path] = CapturedPreferenceRequest(
            method: request.httpMethod,
            contentType: request.value(forHTTPHeaderField: "Content-Type"),
            promptVersion: request.value(forHTTPHeaderField: "X-A2B-Prompt-Version"),
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            timeoutInterval: request.timeoutInterval,
            body: Self.bodyData(in: request)
        )
    }

    func take(path: String) -> CapturedPreferenceRequest? {
        lock.lock()
        defer { lock.unlock() }
        return requests.removeValue(forKey: path)
    }

    private static func bodyData(in request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }

        stream.open()
        defer { stream.close() }

        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4_096)
        defer { buffer.deallocate() }

        var data = Data()
        while true {
            let count = stream.read(buffer, maxLength: 4_096)
            if count < 0 { return nil }
            if count == 0 { return data }
            data.append(buffer, count: count)
        }
    }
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
            PreferenceProxyTestCapture.shared.record(request, path: url.path)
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
