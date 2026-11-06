import Foundation
import MapStore

public enum EndpointType: String, Sendable, Hashable {
    case indoorRoom = "indoor_room", outdoorPoint = "outdoor_point"
}

public struct ResolvedEndpoint: Sendable, Hashable {
    public let type: EndpointType
    public let endpoint: Endpoint
    public let room: Room?
    public let noIndoorDirections: Bool

    public init(type: EndpointType, endpoint: Endpoint, room: Room?, noIndoorDirections: Bool = false) {
        self.type = type
        self.endpoint = endpoint
        self.room = room
        self.noIndoorDirections = noIndoorDirections
    }
}

public enum UnresolvedReason: String, Sendable, Hashable {
    case startingPointRequired = "starting_point_required"
    case noReachableEntrance = "no_reachable_marked_entrance"
    case outlinesUnavailable = "building_outlines_unavailable"
    case noOutdoorPathNearby = "no_mapped_outdoor_path_within_20_metres"
    case invalidCoordinates = "invalid_coordinates"
    case inaccurateFix = "inaccurate_fix"
    case unsupportedCRS = "unsupported_coordinate_system"
    case noSelectableRooms = "no_selectable_rooms"
    case roomLocationUnavailable = "room_location_unavailable"

    public var message: String {
        switch self {
        case .startingPointRequired: "Choose a starting point to find a reachable entrance."
        case .noReachableEntrance: "No usable marked entrance is reachable under the current route restrictions."
        case .outlinesUnavailable: "Building outlines are missing or invalid. Choose a room instead."
        case .noOutdoorPathNearby: "No mapped outdoor path within 20 metres."
        case .inaccurateFix: "Your location isn't accurate enough yet. Wait a moment or choose a room."
        case .invalidCoordinates: "Provide valid latitude and longitude in map zone 17N."
        case .unsupportedCRS: "This map's coordinate system is not supported."
        case .noSelectableRooms: "No rooms are available to select in the nearby buildings. Indoor directions are unavailable."
        case .roomLocationUnavailable: "This room's routing location is missing."
        }
    }
}

public enum EndpointResolution: Sendable, Hashable {
    case resolved(ResolvedEndpoint)
    case alreadyThere(buildingID: String)
    case candidates([Room])
    case ambiguous(rooms: [Room], buildingIDs: [String])
    case selectRoom(buildingIDs: [String])
    case notFound
    case unresolved(UnresolvedReason)
}

/// Consumes VCN-4's directory; routing and outdoor snapping remain in RouteSearch.
public struct EndpointResolver: Sendable {
    let graph: MapGraph
    let search: RouteSearch
    let rooms: [String: Room]
    let aliases: [String: [String]]
    let names: [String: [String]]
    let nodes: [Int: Node]

    public init(graph: MapGraph, search: RouteSearch) {
        self.graph = graph
        self.search = search
        rooms = Dictionary(uniqueKeysWithValues: graph.directory.rooms.map { ($0.roomID, $0) })
        aliases = Dictionary(grouping: graph.directory.aliases, by: \.key).mapValues { $0.map(\.roomID) }
        names = Dictionary(grouping: graph.directory.names, by: \.key).mapValues { $0.map(\.buildingID) }
        nodes = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.nodeID, $0) })
    }

    public func resolve(text: String, other: MapPoint? = nil, from origin: Endpoint? = nil,
                        constraints: Constraints = Constraints()) -> EndpointResolution {
        let key = Self.aliasKey(text)
        guard !key.isEmpty else { return .notFound }
        var matches = Set(aliases[key] ?? [])
        if rooms[text] != nil { matches.insert(text) }
        if matches.isEmpty {
            for room in graph.directory.rooms {
                let number = Self.aliasKey(room.number)
                if key == number || names.contains(where: { name, buildings in
                    buildings.contains(room.buildingID) && (key == name + number || key == number + name)
                }) { matches.insert(room.roomID) }
            }
        }
        let ranked = matches.compactMap { rooms[$0] }.sorted { a, b in
            let aExact = a.roomID == text, bExact = b.roomID == text
            if aExact != bExact { return aExact }
            if let other, let an = nodes[a.nodeID], let bn = nodes[b.nodeID] {
                let ad = hypot(an.x - other.x, an.y - other.y), bd = hypot(bn.x - other.x, bn.y - other.y)
                if ad != bd { return ad < bd }
            }
            return a.roomID < b.roomID
        }
        let buildings = graph.directory.buildings.filter { building in
            (names[key] ?? []).contains(building.buildingID) || Self.aliasKey(building.buildingID) == key
                || Self.aliasKey(building.name) == key
        }
        if !ranked.isEmpty, !buildings.isEmpty {
            return .ambiguous(rooms: Array(ranked.prefix(8)), buildingIDs: buildings.map(\.buildingID).sorted())
        }
        if ranked.count > 1 { return .candidates(Array(ranked.prefix(8))) }
        if let room = ranked.first { return resolve(roomID: room.roomID, from: origin, constraints: constraints) }
        if buildings.isEmpty {
            let input = text.precomposedStringWithCompatibilityMapping.lowercased()
                .replacingOccurrences(of: #"\b(room|rm)\b"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var unmappedBuildings = Set<String>()
            for split in input.indices.dropFirst() {
                let left = String(input[..<split]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(input[split...]).trimmingCharacters(in: .whitespacesAndNewlines)
                for (number, name) in [(left, right), (right, left)] where Self.validRoomNumber(number) {
                    let key = Self.aliasKey(name)
                    for building in graph.directory.buildings where !building.indoorMapped
                        && ((names[key] ?? []).contains(building.buildingID)
                            || Self.aliasKey(building.buildingID) == key || Self.aliasKey(building.name) == key) {
                        unmappedBuildings.insert(building.buildingID)
                    }
                }
            }
            if unmappedBuildings.count > 1 {
                return .ambiguous(rooms: [], buildingIDs: unmappedBuildings.sorted())
            }
            if let building = unmappedBuildings.first {
                return resolve(buildingID: building, from: origin, constraints: constraints)
            }
        }
        guard !buildings.isEmpty else { return .notFound }
        guard buildings.count == 1 else {
            return .ambiguous(rooms: [], buildingIDs: buildings.map(\.buildingID).sorted())
        }
        return resolve(buildingID: buildings[0].buildingID, from: origin, constraints: constraints)
    }

    public func resolve(roomID: String, from origin: Endpoint? = nil,
                        constraints: Constraints = Constraints()) -> EndpointResolution {
        guard let room = rooms[roomID] else { return .notFound }
        guard let building = graph.directory.buildings.first(where: { $0.buildingID == room.buildingID }) else {
            return .unresolved(.roomLocationUnavailable)
        }
        guard building.indoorMapped else {
            return resolve(buildingID: building.buildingID, from: origin, constraints: constraints, room: room)
        }
        let parent = room.suiteParent.flatMap { rooms[$0] }
        guard room.suiteParent == nil || parent != nil, nodes[parent?.nodeID ?? room.nodeID] != nil else {
            return .unresolved(.roomLocationUnavailable)
        }
        return .resolved(ResolvedEndpoint(type: .indoorRoom,
            endpoint: Endpoint(node: parent?.nodeID ?? room.nodeID, isPrivateRoom: room.isPrivate || parent?.isPrivate == true),
            room: room))
    }

    public func resolve(buildingID: String, from origin: Endpoint?,
                        constraints: Constraints = Constraints()) -> EndpointResolution {
        resolve(buildingID: buildingID, from: origin, constraints: constraints, room: nil)
    }

    private func resolve(buildingID: String, from origin: Endpoint?, constraints: Constraints,
                         room: Room?) -> EndpointResolution {
        guard let building = graph.directory.buildings.first(where: { $0.buildingID == buildingID }) else {
            return .notFound
        }
        guard let origin else { return .unresolved(.startingPointRequired) }
        if search.isInside(origin, building: buildingID, constraints: constraints) {
            return .alreadyThere(buildingID: buildingID)
        }
        guard let endpoint = search.entranceDestination(from: origin, building: buildingID, constraints: constraints) else {
            return .unresolved(.noReachableEntrance)
        }
        return .resolved(ResolvedEndpoint(type: .outdoorPoint, endpoint: endpoint, room: room,
                                          noIndoorDirections: !building.indoorMapped))
    }

    public func resolve(latitude: Double, longitude: Double, constraints: Constraints = Constraints()) -> EndpointResolution {
        guard graph.crs == "EPSG:32617" else { return .unresolved(.unsupportedCRS) }
        guard let point = MapPoint.location(latitude: latitude, longitude: longitude) else {
            return .unresolved(.invalidCoordinates)
        }
        return resolve(point: point, constraints: constraints)
    }

    /// NAV-3: only a fix of 20 m or better can start a trip.
    public func resolve(fix: LocationFix, constraints: Constraints = Constraints()) -> EndpointResolution {
        fix.isAccurate ? resolve(point: fix.point, constraints: constraints) : .unresolved(.inaccurateFix)
    }

    public func resolve(point: MapPoint, constraints: Constraints = Constraints()) -> EndpointResolution {
        resolve(point, constraints, inBuilding: nearOutline)
    }

    /// A trip's start rejects anything within 10 m of a building, which is wrong for someone walking past one: about
    /// 15% of points along today's outdoor edges would fail. Only a fix inside a footprint needs a picked room here.
    public func resolve(reroutePoint point: MapPoint, constraints: Constraints = Constraints()) -> EndpointResolution {
        resolve(point, constraints, inBuilding: insideOutline)
    }

    private func resolve(_ point: MapPoint, _ constraints: Constraints,
                         inBuilding: (MapPoint, [MapPoint]) -> Bool) -> EndpointResolution {
        guard graph.crs == "EPSG:32617" else { return .unresolved(.unsupportedCRS) }
        guard point.x.isFinite, point.y.isFinite else { return .unresolved(.invalidCoordinates) }
        let rings = graph.directory.buildings.map { ($0.buildingID, outline($0.footprint)) }
        let nearby = rings.compactMap { id, ring in ring.flatMap { inBuilding(point, $0) ? id : nil } }.sorted()
        if !nearby.isEmpty {
            let selectable = nearby.filter { buildingID in
                graph.directory.rooms.contains { room in
                    guard room.buildingID == buildingID else { return false }
                    if case .resolved = resolve(roomID: room.roomID) { return true }
                    return false
                }
            }
            return selectable.isEmpty ? .unresolved(.noSelectableRooms) : .selectRoom(buildingIDs: selectable)
        }
        guard !rings.isEmpty, rings.allSatisfy({ $0.1 != nil }) else { return .unresolved(.outlinesUnavailable) }
        let endpoint = Endpoint(x: point.x, y: point.y, maxSnapDistanceM: 20)
        let filter = Filter(stepFree: constraints.stepFree, minWidthM: constraints.minWidthM,
                            blocked: search.exclusionMask(constraints))
        guard search.locate(endpoint, starts: true, filter) != nil else { return .unresolved(.noOutdoorPathNearby) }
        return .resolved(ResolvedEndpoint(type: .outdoorPoint, endpoint: endpoint, room: nil))
    }

    // Port of validate.py's ROOM_NUMBER; a parity test prevents the converter and resolver rules drifting.
    static let roomNumberPattern = #"[A-Za-z0-9-]{1,10}"#

    static func validRoomNumber(_ number: String) -> Bool {
        number.range(of: #"\A"# + roomNumberPattern + #"\z"#, options: .regularExpression) != nil
    }

    public static func aliasKey(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: #"\b(room|rm)\b"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[\s.\-]"#, with: "", options: .regularExpression)
    }
}
