import Foundation
import MapStore
@testable import RouteFinder
import SQLite3
import Testing

let repositoryRoot = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized

@Test func checksumMatchesThePublishedVector() throws {
    let vectors = repositoryRoot.appending(path: "tools/convert/tests/vectors")
    let published = try String(contentsOf: vectors.appending(path: "checksum_v1.sha256"), encoding: .utf8)
    #expect(try packageChecksum(at: vectors.appending(path: "checksum_v1.sqlite")).get()
        == "b81180dc1e90d747b51065ffcf01528d2495be107d567a0e0e6ef14051f8d355")
    #expect(published.hasPrefix("b81180dc1e90d747b51065ffcf01528d2495be107d567a0e0e6ef14051f8d355"))
}

@Test func loaderReadsEveryTable() throws {
    let url = try dataURL("A2B_PACKAGE")
    let graph = try loadPackage(at: url).get()
    var db: OpaquePointer?
    #expect(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
    defer { sqlite3_close(db) }
    func count(_ table: String) -> Int {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT count(*) FROM \(table)", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        sqlite3_step(statement)
        return Int(sqlite3_column_int64(statement, 0))
    }
    #expect(graph.nodes.count == count("nodes"))
    #expect(graph.edges.count == count("edges"))
    #expect(graph.floors.count == count("floors"))
    #expect(graph.landings.count == count("vertical_landings"))
    #expect(graph.directory.rooms.count == count("rooms"))
    #expect(graph.directory.aliases.count == count("aliases"))
    #expect(graph.directory.buildings.count == count("buildings"))
    #expect(graph.directory.names.count == count("building_names"))
    #expect(graph.crs == "EPSG:32617")
    let resolver = EndpointResolver(graph: graph, search: try RouteSearch.build(graph).get())
    for room in graph.directory.rooms {
        guard case .resolved(let resolved) = resolver.resolve(roomID: room.roomID) else {
            Issue.record("room did not resolve: \(room.roomID)"); continue
        }
        #expect(resolved.room == room)
        let doors = graph.nodes.filter { $0.kind == .room && $0.refID == (room.suiteParent ?? room.roomID) }.map(\.nodeID)
        #expect(resolved.endpoint == Endpoint(starts: doors, goals: doors, building: nil, isPrivateRoom: room.isPrivate))
    }
    for alias in graph.directory.aliases {
        switch resolver.resolve(text: alias.key) {
        case .resolved(let resolved): #expect(resolved.room?.roomID == alias.roomID)
        case .candidates(let rooms):
            let count = graph.directory.aliases.filter { $0.key == alias.key }.count
            #expect(rooms.contains { $0.roomID == alias.roomID } || count > 8)
        default: Issue.record("alias did not resolve: \(alias.key)")
        }
    }
}

@Test(arguments: [("UPDATE manifest SET value = '2' WHERE key = 'schema_version'", MapStoreError.schemaTooNew(2)),
                  ("UPDATE edges SET length_m = length_m + 1 WHERE edge_id = 1", nil)])
func loaderRefusesATamperedPackage(sql: String, expected: MapStoreError?) throws {
    let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).sqlite")
    try FileManager.default.copyItem(at: dataURL("A2B_PACKAGE"), to: copy)
    defer { try? FileManager.default.removeItem(at: copy) }
    var db: OpaquePointer?
    #expect(sqlite3_open(copy.path, &db) == SQLITE_OK)
    #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)
    switch (loadPackage(at: copy), expected) {
    case (.failure(let error), .some(let expected)): #expect(error == expected)
    case (.failure(.checksumMismatch), nil): break
    case (let result, _): Issue.record("expected a refusal, got \(result)")
    }
}

@Test func loaderReportsAMissingPackage() {
    #expect(throws: MapStoreError.missing) { try loadPackage(at: URL(filePath: "/nonexistent.sqlite")).get() }
}
