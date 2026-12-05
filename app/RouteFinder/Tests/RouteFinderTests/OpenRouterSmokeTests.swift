import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RouteFinder
import Testing

private let openRouterKey = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines)

@Test(.enabled(if: openRouterKey?.isEmpty == false))
func openRouterPreferenceSmoke() async throws {
    let key = try #require(openRouterKey)
    let interpreter = PreferenceInterpreter { input in
        let (data, response) = try await URLSession.shared.data(for: openRouterRequest(key: key, input: input))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode
            Issue.record("OpenRouter HTTP status: \(status.map(String.init) ?? "unknown")")
            throw URLError(.badServerResponse)
        }
        let envelope = try JSONDecoder().decode(OpenRouterEnvelope.self, from: data)
        let content = try #require(envelope.choices.first?.message.content)
        return Data(content.utf8)
    }

    let result = await interpreter.interpret("Give me the fastest walking route", current: nil)
    #expect(result?.preset == .fastest, "The synthetic request should select Fastest within the app's four-second deadline.")
}

@Test func openRouterSmokeRequestsAFreeStructuredReply() async throws {
    let interpreter = PreferenceInterpreter { input in
        let request = try openRouterRequest(key: "unused-test-value", input: input)
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let format = try #require(json["response_format"] as? [String: Any])
        let schema = try #require(format["json_schema"] as? [String: Any])
        #expect(json["model"] as? String == "openrouter/free")
        #expect(format["type"] as? String == "json_schema")
        #expect(schema["strict"] as? Bool == true)
        #expect((json["provider"] as? [String: Bool])?["require_parameters"] == true)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer unused-test-value")
        return Data(#"{"preset":"fastest"}"#.utf8)
    }
    let result = await interpreter.interpret("Fastest, please", current: nil)
    #expect(result?.preset == .fastest)
}

private func openRouterRequest(key: String, input: PreferenceRequest) throws -> URLRequest {
    let schema = try JSONSerialization.jsonObject(with: Data(PreferenceRequest.replySchema.utf8))
    let userContent = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
    var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!)
    request.httpMethod = "POST"
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
        "model": "openrouter/free",
        "messages": [
            ["role": "system", "content": PreferenceRequest.instructions],
            ["role": "user", "content": userContent]
        ],
        "response_format": [
            "type": "json_schema",
            "json_schema": ["name": "a2b_preference", "strict": true, "schema": schema]
        ],
        "provider": ["require_parameters": true]
    ])
    return request
}

private struct OpenRouterEnvelope: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable { let content: String? }
        let message: Message
    }
    let choices: [Choice]
}
