import CryptoKit
import Foundation
import SQLite3

public enum MapStoreError: Error, Equatable {
    case missing
    case unreadable(String)
    case schemaTooNew(Int)
    case checksumMismatch(manifest: String, computed: String)
    case malformed(String)
}

/// The tables `checksum_v1` covers, in hashing order (tools/convert/a2b_convert/checksum.py).
let checksumTables = ["buildings", "building_names", "floors", "nodes", "edges", "rooms", "aliases", "connectors",
                      "vertical_links", "vertical_landings", "entrances"]

/// `loadPackage` (proposal 4.6.1): opens the package read-only, refuses a schema newer than 1 or a checksum that
/// does not match the manifest, and returns the shared graph.
public func loadPackage(at url: URL) -> Result<MapGraph, MapStoreError> {
    Result { () throws(MapStoreError) -> MapGraph in
        let db = try open(url)
        defer { sqlite3_close(db) }
        let manifest = Dictionary(try rows(db, "SELECT key, value FROM manifest") { ($0.text(0) ?? "", $0.text(1) ?? "") },
                                  uniquingKeysWith: { first, _ in first })
        guard let version = manifest["schema_version"].flatMap(Int.init), let checksum = manifest["checksum"] else {
            throw .malformed("manifest has no schema_version or checksum")
        }
        guard version <= 1 else { throw .schemaTooNew(version) }
        let computed = try checksumV1(db)
        guard computed == checksum else { throw .checksumMismatch(manifest: checksum, computed: computed) }
        return MapGraph(
            nodes: try rows(db, "SELECT node_id, kind, floor_id, level, x, y, ref_id FROM nodes ORDER BY node_id") {
                row throws(MapStoreError) in
                Node(nodeID: row.int(0), kind: try row.value(1), floorID: row.text(2), level: row.double(3),
                     x: row.double(4) ?? 0, y: row.double(5) ?? 0, refID: row.text(6))
            },
            edges: try rows(db, """
                SELECT edge_id, from_node, to_node, kind, transition_type, ref_id, length_m, access, step_free,
                       min_clear_width_m, entry, covered, width_m, name, shape, start_bearing_deg, end_bearing_deg,
                       exit_only FROM edges ORDER BY edge_id
                """) { row throws(MapStoreError) in
                Edge(edgeID: row.int(0), fromNode: row.int(1), toNode: row.int(2), kind: try row.value(3),
                     transitionType: row.text(4).flatMap(Edge.TransitionType.init), refID: row.text(5),
                     lengthM: row.double(6) ?? 0, access: try row.value(7), stepFree: row.int(8) == 1,
                     minClearWidthM: row.double(9), entry: try row.value(10), covered: row.int(11) == 1,
                     widthM: row.double(12) ?? 0, name: row.text(13), shape: row.text(14) ?? "",
                     startBearingDeg: row.double(15), endBearingDeg: row.double(16), exitOnly: row.int(17) == 1)
            },
            floors: try rows(db, """
                SELECT floor_id, building_id, label, level, floor_height_m, floorplan_image, image_left, image_bottom,
                       image_right, image_top FROM floors ORDER BY floor_id
                """) { row in
                Floor(floorID: row.text(0) ?? "", buildingID: row.text(1) ?? "", label: row.text(2) ?? "",
                      level: row.double(3) ?? 0, floorHeightM: row.double(4) ?? 0, floorplanImage: row.text(5) ?? "",
                      imageLeft: row.double(6) ?? 0, imageBottom: row.double(7) ?? 0, imageRight: row.double(8) ?? 0,
                      imageTop: row.double(9) ?? 0)
            },
            landings: try rows(db, "SELECT vlink_id, node_id, level FROM vertical_landings ORDER BY vlink_id, node_id") {
                Landing(vlinkID: $0.text(0) ?? "", nodeID: $0.int(1), level: $0.double(2) ?? 0)
            },
            checksum: checksum)
    }
}

/// `checksum_v1` of a package file, as the converter computes it; the published test vector checks the port.
public func packageChecksum(at url: URL) -> Result<String, MapStoreError> {
    Result { () throws(MapStoreError) -> String in
        let db = try open(url)
        defer { sqlite3_close(db) }
        return try checksumV1(db)
    }
}

/// Every table in fixed order, every row in primary-key order, every value with a type tag and big-endian width, so
/// Python and Swift hash the same bytes.
func checksumV1(_ db: OpaquePointer) throws(MapStoreError) -> String {
    var hasher = SHA256()
    for table in checksumTables {
        let columns = try rows(db, "PRAGMA table_info(\(table))") { (name: $0.text(1) ?? "", key: $0.int(5)) }
        let key = columns.filter { $0.key > 0 }.sorted { $0.key < $1.key }.map(\.name)
        hasher.update(data: [UInt8(ascii: "T")] + bigEndian(UInt32(table.utf8.count)) + Array(table.utf8))
        let select = "SELECT \(columns.map(\.name).joined(separator: ", ")) FROM \(table) ORDER BY \(key.joined(separator: ", "))"
        _ = try rows(db, select) { row throws(MapStoreError) in
            var bytes = [UInt8(ascii: "R")]
            for column in 0..<Int32(columns.count) {
                switch sqlite3_column_type(row.statement, column) {
                case SQLITE_NULL: bytes.append(0)
                case SQLITE_INTEGER: bytes += [1] + bigEndian(sqlite3_column_int64(row.statement, column))
                case SQLITE_FLOAT: bytes += [2] + bigEndian(sqlite3_column_double(row.statement, column).bitPattern)
                case SQLITE_TEXT:
                    let text = UnsafeBufferPointer(start: sqlite3_column_text(row.statement, column),
                                                   count: Int(sqlite3_column_bytes(row.statement, column)))
                    bytes += [3] + bigEndian(UInt32(text.count)) + Array(text)
                default: throw .malformed("\(table) holds a blob")
                }
            }
            hasher.update(data: bytes)
        }
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

func bigEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    withUnsafeBytes(of: value.bigEndian, Array.init)
}

func open(_ url: URL) throws(MapStoreError) -> OpaquePointer {
    guard FileManager.default.fileExists(atPath: url.path) else { throw .missing }
    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
        sqlite3_close(db)
        throw .unreadable(url.path)
    }
    return db
}

struct Row {
    let statement: OpaquePointer

    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }

    func double(_ column: Int32) -> Double? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_double(statement, column)
    }

    func text(_ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }

    func value<T: RawRepresentable<String>>(_ column: Int32) throws(MapStoreError) -> T {
        guard let raw = text(column), let value = T(rawValue: raw) else {
            throw .malformed("unknown \(T.self) \(text(column) ?? "NULL")")
        }
        return value
    }
}

func rows<T>(_ db: OpaquePointer, _ sql: String, _ read: (Row) throws(MapStoreError) -> T) throws(MapStoreError) -> [T] {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
        throw .malformed(String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(statement) }
    var result: [T] = []
    while true {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: result.append(try read(Row(statement: statement)))
        case SQLITE_DONE: return result
        default: throw .malformed(String(cString: sqlite3_errmsg(db)))
        }
    }
}
