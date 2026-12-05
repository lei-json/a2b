import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension PreferenceInterpreter {
    /// The proxy resolves the prompt version to fixed instructions and a structured-output schema.
    public init?(proxyURL: URL, session: URLSession = .shared) {
        guard proxyURL.scheme?.lowercased() == "https", let host = proxyURL.host, !host.isEmpty,
              proxyURL.user == nil, proxyURL.password == nil, proxyURL.fragment == nil else { return nil }

        self.init { input in
            var request = URLRequest(url: proxyURL)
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
