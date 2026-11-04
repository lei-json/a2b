import Foundation

/// Base route selection preset chosen by button tap or language model (§4.4.4, §4.8.11).
public enum Preset: String, Codable, CaseIterable, Sendable {
    case fastest
    case balanced
    case stayIndoors = "stay_indoors"
    case avoidBus = "avoid_bus"
}

/// Tolerance for outdoor exposure.
public enum OutdoorTolerance: String, Codable, CaseIterable, Sendable {
    case none
    case low
    case normal
}

/// Lifetime duration of a user preference.
public enum PreferenceScope: String, Codable, CaseIterable, Sendable {
    case thisTrip = "this_trip"
    case today
    case untilChanged = "until_changed"
}

/// Origin of the preference.
public enum PreferenceSource: String, Codable, CaseIterable, Sendable {
    case presetButton = "preset_button"
    case typed
}

/// In-memory immutable preference record (§4.4.4).
public struct Preference: Codable, Equatable, Sendable {
    public let preset: Preset
    public let maxExtraMinutes: Int?
    public let outdoorTolerance: OutdoorTolerance?
    public let fewerFloorChanges: Bool
    public let scope: PreferenceScope
    public let expiresAt: Date?
    public let source: PreferenceSource
    public let rawText: String?

    public init(
        preset: Preset,
        maxExtraMinutes: Int? = nil,
        outdoorTolerance: OutdoorTolerance? = nil,
        fewerFloorChanges: Bool = false,
        scope: PreferenceScope = .thisTrip,
        expiresAt: Date? = nil,
        source: PreferenceSource = .presetButton,
        rawText: String? = nil
    ) {
        self.preset = preset
        self.maxExtraMinutes = maxExtraMinutes.map { max(0, min(15, $0)) }
        self.outdoorTolerance = outdoorTolerance
        self.fewerFloorChanges = fewerFloorChanges
        self.scope = scope
        self.expiresAt = expiresAt
        self.source = source
        self.rawText = rawText
    }

    /// Whether any modifier was applied on top of the preset.
    public var hasModifiers: Bool {
        maxExtraMinutes != nil || outdoorTolerance != nil || fewerFloorChanges
    }
}

/// Persistent record matching the local store `temp_preferences` table (§4.5.2).
public struct PreferenceRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let preset: Preset
    public let maxExtraMinutes: Int?
    public let outdoorTolerance: OutdoorTolerance?
    public let fewerFloorChanges: Bool
    public let scope: PreferenceScope
    public let expiresAt: Date?
    public let source: PreferenceSource
    public let rawText: String?
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        preference: Preference,
        createdAt: Date = .now
    ) {
        self.id = id
        self.preset = preference.preset
        self.maxExtraMinutes = preference.maxExtraMinutes
        self.outdoorTolerance = preference.outdoorTolerance
        self.fewerFloorChanges = preference.fewerFloorChanges
        self.scope = preference.scope
        self.expiresAt = preference.expiresAt
        self.source = preference.source
        self.rawText = preference.rawText
        self.createdAt = createdAt
    }

    public init(
        id: String = UUID().uuidString,
        preset: Preset,
        maxExtraMinutes: Int? = nil,
        outdoorTolerance: OutdoorTolerance? = nil,
        fewerFloorChanges: Bool = false,
        scope: PreferenceScope = .thisTrip,
        expiresAt: Date? = nil,
        source: PreferenceSource = .presetButton,
        rawText: String? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.preset = preset
        self.maxExtraMinutes = maxExtraMinutes.map { max(0, min(15, $0)) }
        self.outdoorTolerance = outdoorTolerance
        self.fewerFloorChanges = fewerFloorChanges
        self.scope = scope
        self.expiresAt = expiresAt
        self.source = source
        self.rawText = rawText
        self.createdAt = createdAt
    }

    public var preference: Preference {
        Preference(
            preset: preset,
            maxExtraMinutes: maxExtraMinutes,
            outdoorTolerance: outdoorTolerance,
            fewerFloorChanges: fewerFloorChanges,
            scope: scope,
            expiresAt: expiresAt,
            source: source,
            rawText: rawText
        )
    }
}
