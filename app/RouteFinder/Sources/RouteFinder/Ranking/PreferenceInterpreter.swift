import Foundation

/// The only dynamic data sent to the preference provider. The configured adapter supplies the fixed instructions
/// and response schema separately so the user's text is treated as input.
public struct PreferenceRequest: Encodable, Sendable {
    public struct CurrentPreference: Encodable, Sendable {
        public let preset: Preset
        public let maxExtraMinutes: Int?
        public let outdoorTolerance: OutdoorTolerance?
        public let fewerFloorChanges: Bool

        enum CodingKeys: String, CodingKey {
            case preset
            case maxExtraMinutes = "max_extra_minutes"
            case outdoorTolerance = "outdoor_tolerance"
            case fewerFloorChanges = "fewer_floor_changes"
        }
    }

    public let text: String
    public let current: CurrentPreference?

    public static var promptVersion: Int { contract.version }
    public static var instructions: String { contract.instructions }
    public static var replySchema: String { contract.schema }

    private static let contract: (version: Int, instructions: String, schema: String) = {
        guard let url = Bundle.module.url(forResource: "preference-contract", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = fields["version"] as? Int,
              let instructions = fields["instructions"] as? String,
              let schema = fields["schema"],
              let schemaData = try? JSONSerialization.data(withJSONObject: schema) else {
            preconditionFailure("The bundled preference contract is invalid")
        }
        return (version, instructions, String(decoding: schemaData, as: UTF8.self))
    }()
}

/// Returns the structured response body. Adapters can use a real provider or a fixture.
public typealias PreferenceProvider = @Sendable (PreferenceRequest) async throws -> Data

public struct PreferenceInterpreter: Sendable {
    private let provider: PreferenceProvider
    private let timeout: Duration

    public init(provider: @escaping PreferenceProvider, timeout: Duration = .seconds(4)) {
        self.provider = provider
        self.timeout = timeout
    }

    /// Returns nil when the typed input should leave the current preference alone.
    public func interpret(_ text: String, current: Preference?) async -> Preference? {
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !text.isEmpty, !Task.isCancelled else { return nil }

        let supported = current.flatMap { $0.preset == .avoidBus ? nil : $0 }
        let request = PreferenceRequest(text: text, current: supported.map {
            .init(preset: $0.preset, maxExtraMinutes: $0.maxExtraMinutes,
                  outdoorTolerance: $0.outdoorTolerance, fewerFloorChanges: $0.fewerFloorChanges)
        })
        guard let body = await providerResponse(within: timeout, operation: { try await provider(request) }),
              !Task.isCancelled, let reply = try? JSONDecoder().decode(PreferenceReply.self, from: body) else {
            return nil
        }
        return reply.preference(mergingInto: supported)
    }
}

private struct PreferenceReply: Decodable {
    let preset: Preset?
    let maxExtraMinutes: Int?
    let outdoorTolerance: OutdoorTolerance?
    let fewerFloorChanges: Bool?
    let offTopic: Bool

    private enum Field: String, CodingKey {
        case preset
        case maxExtraMinutes = "max_extra_minutes"
        case outdoorTolerance = "outdoor_tolerance"
        case fewerFloorChanges = "fewer_floor_changes"
        case offTopic = "off_topic"
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        let decodedPreset = try? fields.decode(Preset.self, forKey: .preset)
        preset = decodedPreset == .avoidBus ? nil : decodedPreset
        let minutes = try? fields.decode(Double.self, forKey: .maxExtraMinutes)
        maxExtraMinutes = minutes.flatMap { value in
            guard value.isFinite, value.rounded(.towardZero) == value else { return nil }
            return Int(max(0, min(15, value)))
        }
        outdoorTolerance = try? fields.decode(OutdoorTolerance.self, forKey: .outdoorTolerance)
        fewerFloorChanges = try? fields.decode(Bool.self, forKey: .fewerFloorChanges)
        offTopic = (try? fields.decode(Bool.self, forKey: .offTopic)) ?? false
    }

    func preference(mergingInto current: Preference?) -> Preference? {
        guard !offTopic, preset != nil || maxExtraMinutes != nil || outdoorTolerance != nil || fewerFloorChanges != nil else {
            return nil
        }
        // A named preset starts fresh. A modifier-only request updates the current preference.
        let previous = preset == nil ? current : nil
        return Preference(
            preset: preset ?? previous?.preset ?? .balanced,
            maxExtraMinutes: maxExtraMinutes ?? previous?.maxExtraMinutes,
            outdoorTolerance: outdoorTolerance ?? previous?.outdoorTolerance,
            fewerFloorChanges: fewerFloorChanges ?? previous?.fewerFloorChanges ?? false,
            source: .typed
        )
    }
}
