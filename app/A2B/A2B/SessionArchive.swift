import Foundation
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

@MainActor
final class SessionArchive {
    let container: ModelContainer
    private let context: ModelContext
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init() throws {
        container = try ModelContainer(for: StoredNavigationSession.self, StoredSessionEvent.self)
        context = ModelContext(container)
    }

    func unfinished() throws -> (session: NavigationSession, inputs: TripInputs, updatedAt: Date, mapPackageVersion: String)? {
        guard let stored = try context.fetch(FetchDescriptor<StoredNavigationSession>())
            .filter({ $0.status == "active" })
            .max(by: { $0.updatedAt < $1.updatedAt }),
              let session = try? decoder.decode(NavigationSession.self, from: stored.sessionData),
              let inputs = try? decoder.decode(TripInputs.self, from: stored.inputsData) else { return nil }
        return (session, inputs, stored.updatedAt, stored.mapPackageVersion)
    }

    func save(_ session: NavigationSession, inputs: TripInputs, mapPackageVersion: String,
              at now: Date = .now) throws {
        let id = session.id.uuidString
        let rows = try context.fetch(FetchDescriptor<StoredNavigationSession>())
        let row = rows.first { $0.sessionID == id } ?? StoredNavigationSession(
            sessionID: id, updatedAt: now, status: "active", mapPackageVersion: mapPackageVersion,
            sessionData: Data(), inputsData: Data(), eventCount: 0)
        if !rows.contains(where: { $0.sessionID == id }) { context.insert(row) }
        row.updatedAt = now
        row.status = session.state == .ended || session.state == .arrived ? "ended" : "active"
        row.mapPackageVersion = mapPackageVersion
        row.sessionData = try encoder.encode(session)
        row.inputsData = try encoder.encode(inputs)
        if row.eventCount < session.events.count {
            for event in session.events.dropFirst(row.eventCount) {
                context.insert(StoredSessionEvent(sessionID: id, createdAt: now, fromState: event.from.rawValue,
                                                  toState: event.to.rawValue, trigger: event.trigger.rawValue))
            }
            row.eventCount = session.events.count
        }
        try context.save()
    }

    func expire(_ session: inout NavigationSession, inputs: TripInputs, mapPackageVersion: String,
                at now: Date = .now) throws {
        try session.timeOut()
        try save(session, inputs: inputs, mapPackageVersion: mapPackageVersion, at: now)
        let rows = try context.fetch(FetchDescriptor<StoredNavigationSession>())
        rows.first { $0.sessionID == session.id.uuidString }?.status = "timed_out"
        try context.save()
    }

    func discard(_ session: inout NavigationSession, inputs: TripInputs, mapPackageVersion: String,
                 at now: Date = .now) throws {
        if session.state != .ended && session.state != .arrived { try session.cancel() }
        try save(session, inputs: inputs, mapPackageVersion: mapPackageVersion, at: now)
    }

    func remove(_ id: UUID) throws {
        let key = id.uuidString
        for row in try context.fetch(FetchDescriptor<StoredNavigationSession>()) where row.sessionID == key {
            context.delete(row)
        }
        for row in try context.fetch(FetchDescriptor<StoredSessionEvent>()) where row.sessionID == key {
            context.delete(row)
        }
        try context.save()
    }
}
