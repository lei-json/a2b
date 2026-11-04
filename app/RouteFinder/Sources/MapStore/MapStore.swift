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
        let db = try openReadOnly(url)
        defer { sqlite3_close(db) }
        let manifest = Dictionary(try rows(db, "SELECT key, value FROM manifest") { row throws(MapStoreError) in
                                    (try row.string(0), try row.string(1)) },
                                  uniquingKeysWith: { first, _ in first })
        guard let version = manifest["schema_version"].flatMap(Int.init), let checksum = manifest["checksum"] else {
            throw .malformed("manifest has no schema_version or checksum")
        }
        guard version <= 1 else { throw .schemaTooNew(version) }
        let computed = try checksumV1(db)
        guard computed == checksum else { throw .checksumMismatch(manifest: checksum, computed: computed) }
        // Every NOT NULL column is read as required: a NULL or an unknown value refuses the package rather than
        // becoming 0, "" or nil and routing on it.
        return MapGraph(
            nodes: try rows(db, "SELECT node_id, kind, floor_id, level, x, y, ref_id FROM nodes ORDER BY node_id") {
                row throws(MapStoreError) in
                Node(nodeID: try row.int(0), kind: try row.value(1), floorID: row.optionalString(2),
                     level: try row.optionalReal(3), x: try row.real(4), y: try row.real(5), refID: row.optionalString(6))
            },
            edges: try rows(db, """
                SELECT edge_id, from_node, to_node, kind, transition_type, ref_id, length_m, access, step_free,
                       min_clear_width_m, entry, covered, width_m, name, shape, start_bearing_deg, end_bearing_deg,
                       exit_only FROM edges ORDER BY edge_id
                """) { row throws(MapStoreError) in
                Edge(edgeID: try row.int(0), fromNode: try row.int(1), toNode: try row.int(2), kind: try row.value(3),
                     transitionType: try row.optionalValue(4), refID: row.optionalString(5), lengthM: try row.real(6),
                     access: try row.value(7), stepFree: try row.flag(8), minClearWidthM: try row.optionalReal(9),
                     entry: try row.value(10), covered: try row.flag(11), widthM: try row.real(12),
                     name: row.optionalString(13), shape: try row.string(14), startBearingDeg: try row.optionalReal(15),
                     endBearingDeg: try row.optionalReal(16), exitOnly: try row.flag(17))
            },
            floors: try rows(db, """
                SELECT floor_id, building_id, label, level, floor_height_m, floorplan_image, image_left, image_bottom,
                       image_right, image_top FROM floors ORDER BY floor_id
                """) { row throws(MapStoreError) in
                Floor(floorID: try row.string(0), buildingID: try row.string(1), label: try row.string(2),
                      level: try row.real(3), floorHeightM: try row.real(4), floorplanImage: try row.string(5),
                      imageLeft: try row.real(6), imageBottom: try row.real(7), imageRight: try row.real(8),
                      imageTop: try row.real(9))
            },
            landings: try rows(db, "SELECT vlink_id, node_id, level FROM vertical_landings ORDER BY vlink_id, node_id") {
                row throws(MapStoreError) in
                Landing(vlinkID: try row.string(0), nodeID: try row.int(1), level: try row.real(2))
            },
            checksum: checksum,
            directory: MapDirectory(
                buildings: try rows(db, "SELECT building_id, name, footprint, indoor_mapped, destination_node_id FROM buildings ORDER BY building_id") {
                    row throws(MapStoreError) in
                    Building(buildingID: try row.string(0), name: try row.string(1), footprint: row.optionalString(2),
                             indoorMapped: try row.flag(3), destinationNodeID: try row.optionalInt(4))
                },
                names: try rows(db, "SELECT name_key, building_id FROM building_names ORDER BY name_key, building_id") {
                    row throws(MapStoreError) in
                    BuildingName(key: try row.string(0), buildingID: try row.string(1))
                },
                rooms: try rows(db, "SELECT room_id, building_id, floor_id, room_number, node_id, access, suite_parent FROM rooms ORDER BY room_id") {
                    row throws(MapStoreError) in
                    Room(roomID: try row.string(0), buildingID: try row.string(1), floorID: try row.string(2),
                         number: try row.string(3), nodeID: try row.int(4), isPrivate: try row.string(5) == "private",
                         suiteParent: row.optionalString(6))
                },
                aliases: try rows(db, "SELECT alias_key, room_id FROM aliases ORDER BY alias_key, room_id") {
                    row throws(MapStoreError) in
                    RoomAlias(key: try row.string(0), roomID: try row.string(1))
                }), crs: manifest["crs"] ?? "")
    }
}

/// `checksum_v1` of a package file, as the converter computes it; the published test vector checks the port.
public func packageChecksum(at url: URL) -> Result<String, MapStoreError> {
    Result { () throws(MapStoreError) -> String in
        let db = try openReadOnly(url)
        defer { sqlite3_close(db) }
        return try checksumV1(db)
    }
}

/// Every table in fixed order, every row in primary-key order, every value with a type tag and big-endian width, so
/// Python and Swift hash the same bytes.
func checksumV1(_ db: OpaquePointer) throws(MapStoreError) -> String {
    var hasher = SHA256()
    for table in checksumTables {
        let columns = try rows(db, "PRAGMA table_info(\(table))") { row throws(MapStoreError) in
            (name: try row.string(1), key: try row.int(5))
        }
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
    return hexDigits(hasher.finalize())
}

/// Lower-case hex, the form checksum_v1 and path_id are published in.
public func hexDigits(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
}

func bigEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    withUnsafeBytes(of: value.bigEndian, Array.init)
}

func openReadOnly(_ url: URL) throws(MapStoreError) -> OpaquePointer {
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


    func optionalString(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }

    func optionalValue<T: RawRepresentable<String>>(_ column: Int32) throws(MapStoreError) -> T? {
        guard let raw = optionalString(column) else { return nil }
        guard let value = T(rawValue: raw) else { throw .malformed("unknown \(T.self) \(raw)") }
        return value
    }

    func optionalInt(_ column: Int32) throws(MapStoreError) -> Int? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : try int(column)
    }

    func int(_ column: Int32) throws(MapStoreError) -> Int {
        guard sqlite3_column_type(statement, column) == SQLITE_INTEGER else {
            throw .malformed("a required integer column holds NULL or another type")
        }
        return Int(sqlite3_column_int64(statement, column))
    }

    /// 0 or 1 only, so a stray 2 is refused rather than read as false.
    func flag(_ column: Int32) throws(MapStoreError) -> Bool {
        switch try int(column) {
        case 0: false
        case 1: true
        case let value: throw .malformed("flag column holds \(value)")
        }
    }

    func real(_ column: Int32) throws(MapStoreError) -> Double {
        guard let value = try optionalReal(column) else { throw .malformed("NULL in a required real column") }
        return value
    }

    /// Text in a REAL column would read as 0.0, so only numbers are accepted.
    func optionalReal(_ column: Int32) throws(MapStoreError) -> Double? {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_NULL: nil
        case SQLITE_FLOAT, SQLITE_INTEGER: sqlite3_column_double(statement, column)
        default: throw .malformed("a real column holds text or a blob")
        }
    }

    func string(_ column: Int32) throws(MapStoreError) -> String {
        guard let value = optionalString(column) else { throw .malformed("NULL in a required text column") }
        return value
    }

    func value<T: RawRepresentable<String>>(_ column: Int32) throws(MapStoreError) -> T {
        guard let value: T = try optionalValue(column) else { throw .malformed("NULL \(T.self)") }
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
