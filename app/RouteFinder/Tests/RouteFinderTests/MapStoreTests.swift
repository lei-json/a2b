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
    var versionQuery: OpaquePointer?
    try #require(sqlite3_prepare_v2(db, "SELECT value FROM manifest WHERE key = 'package_version'",
                                  -1, &versionQuery, nil) == SQLITE_OK)
    defer { sqlite3_finalize(versionQuery) }
    try #require(sqlite3_step(versionQuery) == SQLITE_ROW)
    let storedVersion = try #require(sqlite3_column_text(versionQuery, 0))
    #expect(graph.packageVersion == String(cString: storedVersion))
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
                  ("UPDATE manifest SET value = '2' WHERE key = 'schema_version'; DELETE FROM manifest WHERE key = 'coverage'",
                   MapStoreError.schemaTooNew(2)),
                  ("UPDATE manifest SET value = 'wrong digest' WHERE key = 'checksum'", nil),
                  ("UPDATE edges SET length_m = length_m + 1 WHERE edge_id = 1", nil)])
func loaderRefusesATamperedPackage(sql: String, expected: MapStoreError?) throws {
    switch (try loadModifiedPackage(sql: sql), expected) {
    case (.failure(let error), .some(let expected)): #expect(error == expected)
    case (.failure(.checksumMismatch), nil): break
    case (let result, _): Issue.record("expected a refusal, got \(result)")
    }
}

@Test(arguments: ["package_version", "schema_version", "coverage", "crs", "buildings", "built_at",
                  "source_commit", "tool_version", "node_count", "edge_count", "room_count", "attribution", "checksum"])
func loaderRejectsMissingAndBlankManifestFields(key: String) throws {
    // These edits leave the map rows and their recomputed checksum alone.
    for sql in ["DELETE FROM manifest WHERE key = '\(key)'",
                "UPDATE manifest SET value = '' WHERE key = '\(key)'",
                "UPDATE manifest SET value = char(9, 10, 32) WHERE key = '\(key)'"] {
        try expectMalformedManifest(sql: sql, key: key)
    }
}

@Test(arguments: [("node_count", "0"), ("edge_count", "0"), ("room_count", "0"),
                  ("node_count", "-1"), ("edge_count", "many"), ("room_count", "1.5"),
                  ("schema_version", "invalid"), ("schema_version", "0"), ("schema_version", "-1"),
                  ("coverage", "invalid"), ("crs", "EPSG:4326")])
func loaderRejectsInvalidManifestValues(key: String, value: String) throws {
    try expectMalformedManifest(sql: "UPDATE manifest SET value = '\(value)' WHERE key = '\(key)'", key: key)
}

@Test(arguments: ["skeletal", "mvp", "sg1", "sg2"])
func loaderAcceptsDocumentedCoverageAndExtraManifestFields(coverage: String) throws {
    let graph = try loadModifiedPackage(sql: """
        UPDATE manifest SET value = '\(coverage)' WHERE key = 'coverage';
        UPDATE manifest SET value = 'unknown' WHERE key = 'source_commit';
        INSERT INTO manifest VALUES ('future_field', 'extra build information');
        """).get()
    #expect(graph.packageVersion != nil)
}

private func expectMalformedManifest(sql: String, key: String) throws {
    let result = try loadModifiedPackage(sql: sql)
    // Check the reported field so a failure elsewhere cannot make this case pass.
    guard case .failure(.malformed(let message)) = result else {
        Issue.record("expected a malformed manifest for \(key), got \(result)")
        return
    }
    #expect(message.hasPrefix("manifest \(key) "))
}

private func loadModifiedPackage(sql: String) throws -> Result<MapGraph, MapStoreError> {
    // Use a disposable copy so these tests never change the input package or app assets.
    let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).sqlite")
    try FileManager.default.copyItem(at: dataURL("A2B_PACKAGE"), to: copy)
    defer { try? FileManager.default.removeItem(at: copy) }
    do {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(copy.path, &db) == SQLITE_OK)
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
    return loadPackage(at: copy)
}

@Test func loaderReportsAMissingPackage() {
    #expect(throws: MapStoreError.missing) { try loadPackage(at: URL(filePath: "/nonexistent.sqlite")).get() }
}
