import Foundation
import MapStore
import RouteFinder

struct SavedTrip: Codable {
    struct PreviewOption: Codable {
        let pathID: String
        let explanation: String?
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

    private(set) var version = Self.version
    let savedAt: Date
    let packageVersion: String?
    let mapChecksum: String
    let destination: Destination
    let origin: TripStart?
    let wheelchair: Bool
    let preference: Preference?
    let navigation: NavigationSession.Checkpoint
    var previewOptions: [PreviewOption]?

    func isCurrent(at now: Date) -> Bool {
        version == Self.version && (0...Self.maximumAge).contains(now.timeIntervalSince(savedAt))
    }

    func matches(_ map: MapGraph) -> Bool {
        packageVersion == map.packageVersion && mapChecksum == map.checksum
    }
}

struct TripCheckpointStore {
    let url: URL

    static var live: Self? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first.map {
            Self(url: $0.appending(path: "A2B/active-trip.json"))
        }
    }

    func load() throws -> SavedTrip? {
        do {
            return try JSONDecoder().decode(SavedTrip.self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    func save(_ trip: SavedTrip) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(trip).write(to: url, options: .atomic)
    }

    func discard() {
        try? FileManager.default.removeItem(at: url)
    }
}
