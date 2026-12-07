import Foundation
import MapStore
import RouteFinder
import SwiftData

@Model
final class StoredNavigationSession {
    @Attribute(.unique) var sessionID: String
    var updatedAt: Date
    var status: String
    var mapPackageVersion: String
    var sessionData: Data
    var inputsData: Data
    var eventCount: Int

    init(sessionID: String, updatedAt: Date, status: String, mapPackageVersion: String,
         sessionData: Data, inputsData: Data, eventCount: Int) {
        self.sessionID = sessionID
        self.updatedAt = updatedAt
        self.status = status
        self.mapPackageVersion = mapPackageVersion
        self.sessionData = sessionData
        self.inputsData = inputsData
        self.eventCount = eventCount
    }
}

@Model
final class StoredSessionEvent {
    var sessionID: String
    var createdAt: Date
    var fromState: String
    var toState: String
    var trigger: String

    init(sessionID: String, createdAt: Date, fromState: String, toState: String, trigger: String) {
        self.sessionID = sessionID
        self.createdAt = createdAt
        self.fromState = fromState
        self.toState = toState
        self.trigger = trigger
    }
}

struct SavedTrip: Codable {
    struct PreviewOption: Codable {
        let pathID: String
        let explanation: String?
    }

    struct Metadata: Codable {
        let version: Int
        let sessionID: UUID
        let savedAt: Date
        let packageVersion: String?
        let mapChecksum: String
        let destination: Destination
        let origin: TripStart?
        let wheelchair: Bool
        let preference: Preference?
        let previewOptions: [PreviewOption]?
    }

    enum Destination: Codable {
        case room(String)
        case building(String)

        init(_ place: TripPlace) {
            switch place {
            case .room(let room): self = .room(room.roomID)
            case .building(let id, _): self = .building(id)
            }
        }

        func resolve(in directory: MapDirectory) -> TripPlace? {
            switch self {
            case .room(let id):
                return directory.rooms.first { $0.roomID == id && !$0.isPrivate }.map(TripPlace.room)
            case .building(let id):
                return directory.buildings.first { $0.buildingID == id }.map { .building(id: id, name: $0.name) }
            }
        }
    }

    static let version = 1
    private static let maximumAge: TimeInterval = 2 * 60 * 60

    let metadata: Metadata
    let navigation: NavigationSession.Checkpoint

    var version: Int { metadata.version }
    var sessionID: UUID { metadata.sessionID }
    var savedAt: Date { metadata.savedAt }
    var packageVersion: String? { metadata.packageVersion }
    var mapChecksum: String { metadata.mapChecksum }
    var destination: Destination { metadata.destination }
    var origin: TripStart? { metadata.origin }
    var wheelchair: Bool { metadata.wheelchair }
    var preference: Preference? { metadata.preference }
    var previewOptions: [PreviewOption]? { metadata.previewOptions }

    init(sessionID: UUID, savedAt: Date, packageVersion: String?, mapChecksum: String,
         destination: Destination, origin: TripStart?, wheelchair: Bool, preference: Preference?,
         navigation: NavigationSession.Checkpoint, previewOptions: [PreviewOption]?) {
        metadata = Metadata(version: Self.version, sessionID: sessionID, savedAt: savedAt,
                            packageVersion: packageVersion, mapChecksum: mapChecksum, destination: destination,
                            origin: origin, wheelchair: wheelchair, preference: preference,
                            previewOptions: previewOptions)
        self.navigation = navigation
    }

    init(metadata: Metadata, navigation: NavigationSession.Checkpoint) {
        self.metadata = metadata
        self.navigation = navigation
    }

    func isCurrent(at now: Date) -> Bool {
        version == Self.version && (0...Self.maximumAge).contains(now.timeIntervalSince(savedAt))
    }

    func matches(_ map: MapGraph) -> Bool {
        packageVersion == map.packageVersion && mapChecksum == map.checksum
    }

    private enum CodingKeys: String, CodingKey {
        case version, sessionID, savedAt, packageVersion, mapChecksum, destination, origin
        case wheelchair, preference, navigation, previewOptions
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let navigation = try values.decode(NavigationSession.Checkpoint.self, forKey: .navigation)
        let decodedSessionID = try values.decodeIfPresent(UUID.self, forKey: .sessionID) ?? navigation.sessionID
        guard let sessionID = decodedSessionID else {
            throw DecodingError.dataCorruptedError(forKey: .navigation, in: values,
                                                    debugDescription: "Checkpoint has no session identifier")
        }
        metadata = Metadata(version: try values.decodeIfPresent(Int.self, forKey: .version) ?? Self.version,
                            sessionID: sessionID, savedAt: try values.decode(Date.self, forKey: .savedAt),
                            packageVersion: try values.decodeIfPresent(String.self, forKey: .packageVersion),
                            mapChecksum: try values.decode(String.self, forKey: .mapChecksum),
                            destination: try values.decode(Destination.self, forKey: .destination),
                            origin: try values.decodeIfPresent(TripStart.self, forKey: .origin),
                            wheelchair: try values.decode(Bool.self, forKey: .wheelchair),
                            preference: try values.decodeIfPresent(Preference.self, forKey: .preference),
                            previewOptions: try values.decodeIfPresent([PreviewOption].self, forKey: .previewOptions))
        self.navigation = navigation
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(version, forKey: .version)
        try values.encode(sessionID, forKey: .sessionID)
        try values.encode(savedAt, forKey: .savedAt)
        try values.encodeIfPresent(packageVersion, forKey: .packageVersion)
        try values.encode(mapChecksum, forKey: .mapChecksum)
        try values.encode(destination, forKey: .destination)
        try values.encodeIfPresent(origin, forKey: .origin)
        try values.encode(wheelchair, forKey: .wheelchair)
        try values.encodeIfPresent(preference, forKey: .preference)
        try values.encode(navigation, forKey: .navigation)
        try values.encodeIfPresent(previewOptions, forKey: .previewOptions)
    }
}

@MainActor
final class SessionArchive {
    let container: ModelContainer
    private let context: ModelContext
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(inMemory: Bool = false) throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: inMemory)
        container = try ModelContainer(for: StoredNavigationSession.self, StoredSessionEvent.self,
                                       configurations: configuration)
        context = ModelContext(container)
        if !inMemory { importLegacyCheckpointIfPresent() }
    }

    func unfinished() throws -> SavedTrip? {
        let active = try context.fetch(FetchDescriptor<StoredNavigationSession>())
            .filter { $0.status == "active" }
            .sorted { $0.updatedAt > $1.updatedAt }
        for row in active {
            if let checkpoint = try? decoder.decode(NavigationSession.Checkpoint.self, from: row.sessionData),
               let metadata = try? decoder.decode(SavedTrip.Metadata.self, from: row.inputsData),
               checkpoint.sessionID == metadata.sessionID {
                return SavedTrip(metadata: metadata, navigation: checkpoint)
            }
            if let trip = migrateLegacySession(row) {
                try save(trip, at: row.updatedAt)
                return trip
            }
            try remove(sessionID: row.sessionID)
        }
        return nil
    }

    func save(_ trip: SavedTrip, at now: Date = .now) throws {
        guard trip.navigation.sessionID == trip.sessionID else { throw ArchiveError.invalidCheckpoint }
        let id = trip.sessionID.uuidString
        let rows = try context.fetch(FetchDescriptor<StoredNavigationSession>())
        let row = rows.first { $0.sessionID == id } ?? StoredNavigationSession(
            sessionID: id, updatedAt: now, status: "active",
            mapPackageVersion: trip.packageVersion ?? trip.mapChecksum,
            sessionData: Data(), inputsData: Data(), eventCount: 0)
        if !rows.contains(where: { $0.sessionID == id }) { context.insert(row) }
        row.updatedAt = now
        row.status = "active"
        row.mapPackageVersion = trip.packageVersion ?? trip.mapChecksum
        row.sessionData = try encoder.encode(trip.navigation)
        row.inputsData = try encoder.encode(trip.metadata)
        try appendEvents(trip.navigation.eventHistory, to: row, at: now)
        try context.save()
    }

    func finish(_ session: NavigationSession, inputs: TripInputs, mapPackageVersion: String?, mapChecksum: String,
                at now: Date = .now) throws {
        let id = session.id.uuidString
        let rows = try context.fetch(FetchDescriptor<StoredNavigationSession>())
        let row = rows.first { $0.sessionID == id } ?? StoredNavigationSession(
            sessionID: id, updatedAt: now, status: "ended",
            mapPackageVersion: mapPackageVersion ?? mapChecksum,
            sessionData: Data(), inputsData: Data(), eventCount: 0)
        if !rows.contains(where: { $0.sessionID == id }) { context.insert(row) }
        row.updatedAt = now
        row.status = "ended"
        row.mapPackageVersion = mapPackageVersion ?? mapChecksum
        var finishedInputs = inputs
        finishedInputs.preference = nil
        row.sessionData = try encoder.encode(session)
        row.inputsData = try encoder.encode(finishedInputs)
        try appendEvents(session.events, to: row, at: now)
        try context.save()
    }

    func remove(_ id: UUID) throws {
        try remove(sessionID: id.uuidString)
    }

    private func migrateLegacySession(_ row: StoredNavigationSession) -> SavedTrip? {
        guard let session = try? decoder.decode(NavigationSession.self, from: row.sessionData),
              let inputs = try? decoder.decode(TripInputs.self, from: row.inputsData),
              let destination = inputs.destination,
              let checkpoint = session.checkpoint() else { return nil }
        let packageVersion = row.mapPackageVersion == session.activeRoute.packageChecksum
            ? nil : row.mapPackageVersion
        let preview = session.state == .planned ? session.options.map {
            SavedTrip.PreviewOption(pathID: $0.path.pathID, explanation: nil)
        } : nil
        return SavedTrip(sessionID: session.id, savedAt: row.updatedAt, packageVersion: packageVersion,
                         mapChecksum: session.activeRoute.packageChecksum, destination: .init(destination),
                         origin: inputs.start, wheelchair: inputs.wheelchair,
                         preference: inputs.preference, navigation: checkpoint, previewOptions: preview)
    }

    private func importLegacyCheckpointIfPresent() {
        guard let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        let url = directory.appending(path: "A2B/active-trip.json")
        guard let data = try? Data(contentsOf: url) else { return }
        guard let trip = try? decoder.decode(SavedTrip.self, from: data), trip.isCurrent(at: .now) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        do {
            try save(trip, at: trip.savedAt)
            try FileManager.default.removeItem(at: url)
        } catch {
            // Keep the legacy file so a later launch can retry the migration.
        }
    }

    private func remove(sessionID: String) throws {
        for row in try context.fetch(FetchDescriptor<StoredNavigationSession>()) where row.sessionID == sessionID {
            context.delete(row)
        }
        for row in try context.fetch(FetchDescriptor<StoredSessionEvent>()) where row.sessionID == sessionID {
            context.delete(row)
        }
        try context.save()
    }

    private func appendEvents(_ events: [NavigationSession.Event], to row: StoredNavigationSession,
                              at now: Date) throws {
        guard row.eventCount < events.count else { return }
        for event in events.dropFirst(row.eventCount) {
            context.insert(StoredSessionEvent(sessionID: row.sessionID, createdAt: now,
                                              fromState: event.from.rawValue, toState: event.to.rawValue,
                                              trigger: event.trigger.rawValue))
        }
        row.eventCount = events.count
    }

    private enum ArchiveError: Error {
        case invalidCheckpoint
    }
}
