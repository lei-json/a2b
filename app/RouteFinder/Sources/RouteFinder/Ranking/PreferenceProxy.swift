import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension PreferenceInterpreter {
    /// The proxy resolves the prompt version to fixed instructions and a structured-output schema.
    public init?(proxyURL: URL, session: URLSession? = nil) {
        guard proxyURL.scheme?.lowercased() == "https", let host = proxyURL.host, !host.isEmpty,
              proxyURL.user == nil, proxyURL.password == nil, proxyURL.fragment == nil else { return nil }
        var endpoint = URLComponents(url: proxyURL, resolvingAgainstBaseURL: false)
        if endpoint?.path.isEmpty == true || endpoint?.path == "/" {
            endpoint?.path = "/interpret"
        }
        guard let endpointURL = endpoint?.url else { return nil }

        let session = session ?? PreferenceProxySession.shared
        self.init { input in
            var request = URLRequest(url: endpointURL)
            request.timeoutInterval = PreferenceProxySession.requestTimeout
            request.httpMethod = "POST"
            request.httpShouldHandleCookies = false
            request.setValue("A2B", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(String(PreferenceRequest.promptVersion), forHTTPHeaderField: "X-A2B-Prompt-Version")
            request.httpBody = try JSONEncoder().encode(input)

            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            return data
        }
    }
}

enum PreferenceProxySession {
    static let requestTimeout: TimeInterval = 20

    static let shared: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        return URLSession(configuration: configuration)
    }()
}
