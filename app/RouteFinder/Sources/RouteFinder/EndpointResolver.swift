import Foundation
import MapStore

public enum EndpointType: String, Sendable, Hashable, Codable {
    case indoorRoom = "indoor_room", outdoorPoint = "outdoor_point"
}

public struct ResolvedEndpoint: Sendable, Hashable, Codable {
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

public struct NearbyEntrance: Sendable, Hashable {
    public let entranceID: String
    public let label: String
    public let distanceM: Double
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
    case noDestinationData = "no_destination_data"

    public var message: String {
        switch self {
        case .startingPointRequired: "Choose a starting point to find a reachable entrance."
        case .noReachableEntrance: "No usable entrance is reachable with your current settings."
        case .outlinesUnavailable: "We can't tell which building you're near. Choose a room instead."
        case .noOutdoorPathNearby: "You're too far from a mapped path. Choose a room or a spot on the map."
        case .inaccurateFix: "Your location isn't accurate enough yet. Wait a moment or choose a room."
        case .invalidCoordinates: "We couldn't read that location. Choose a room or a spot on the map."
        case .unsupportedCRS: "This map can't be used for that location. Choose a room instead."
        case .noSelectableRooms: "No rooms are available nearby, so indoor directions aren't available here."
        case .roomLocationUnavailable: "We don't have a location for this room."
        case .noDestinationData: "We don't have a walking destination for this building yet."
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

/// A result as someone types. Never carries an internal ID to show: a building has its name and a room its number.
public enum SearchSuggestion: Sendable, Hashable {
    case room(Room)
    case building(Building)
    case entrance(label: String, ResolvedEndpoint)
}

/// Consumes VCN-4's directory; routing and outdoor snapping remain in RouteSearch.
public struct EndpointResolver: Sendable {
    let graph: MapGraph
    let search: RouteSearch
    private let buildingOutlines: [(id: String, ring: [MapPoint]?, indoorMapped: Bool)]
    let rooms: [String: Room]
    let aliases: [String: [String]]
    let names: [String: [String]]
    let nodes: [Int: Node]
    /// Every door of a room: each traced door point is a room node carrying the room's id, and `rooms.node_id` names
    /// only the first.
    let doors: [String: [Int]]

    public init(graph: MapGraph, search: RouteSearch) {
        self.graph = graph
        self.search = search
        buildingOutlines = graph.directory.buildings.map { ($0.buildingID, outline($0.footprint), $0.indoorMapped) }
        rooms = Dictionary(uniqueKeysWithValues: graph.directory.rooms.map { ($0.roomID, $0) })
        aliases = Dictionary(grouping: graph.directory.aliases, by: \.key).mapValues { $0.map(\.roomID) }
        names = Dictionary(grouping: graph.directory.names, by: \.key).mapValues { $0.map(\.buildingID) }
        nodes = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.nodeID, $0) })
        doors = Dictionary(grouping: graph.nodes.compactMap { node in node.kind == .room ? node.refID.map { ($0, node.nodeID) } : nil },
                           by: \.0).mapValues { $0.map(\.1) }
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

    /// As-you-type results, leaving `resolve(text:)` to settle on one place once a choice is made. Entrances are only for
    /// picking a start: a door can be where someone stands, while a building destination already picks its own door. They
    /// are named after the nearest public room, because the package has no entrance names. Shorter keys rank first, since
    /// a complete room number should beat every longer one it prefixes.
    public func suggestions(for text: String, includingEntrances: Bool = false, limit: Int = 8) -> [SearchSuggestion] {
        let key = Self.aliasKey(text)
        guard !key.isEmpty else { return [] }
        func nameKeys(_ building: Building) -> [String] {
            names.filter { $0.value.contains(building.buildingID) }.map(\.key)
                + [Self.aliasKey(building.buildingID), Self.aliasKey(building.name)]
        }
        let matched = graph.directory.buildings.filter { nameKeys($0).contains { $0.hasPrefix(key) } }
            .sorted { $0.buildingID < $1.buildingID }
        let buildingKeys = Dictionary(uniqueKeysWithValues: graph.directory.buildings.map { ($0.buildingID, nameKeys($0)) })
        let aliasesByRoom = Dictionary(grouping: graph.directory.aliases, by: \.roomID)
        let rooms = graph.directory.rooms.compactMap { room -> (length: Int, room: Room)? in
            let number = Self.aliasKey(room.number)
            let keys = [number] + (aliasesByRoom[room.roomID] ?? []).map(\.key)
                + (buildingKeys[room.buildingID] ?? []).flatMap { [$0 + number, number + $0] }
            return keys.filter { $0.hasPrefix(key) }.map(\.count).min().map { ($0, room) }
        }.sorted { ($0.length, $0.room.roomID) < ($1.length, $1.room.roomID) }.map(\.room)
        let matchedIDs = Set(matched.map(\.buildingID))
        let entrances = !includingEntrances ? []
            : self.entrances { matchedIDs.contains($0) || "entrance".hasPrefix(key) }.map { SearchSuggestion.entrance(label: $0.label, $0.endpoint) }
        return Array((matched.map(SearchSuggestion.building) + entrances + rooms.map(SearchSuggestion.room)).prefix(limit))
    }

    /// Every door of the buildings `include` accepts, in node order, named after the nearest public room on its floor.
    public func entrances(where include: (_ buildingID: String) -> Bool = { _ in true })
        -> [(buildingID: String, entranceID: String, label: String, endpoint: ResolvedEndpoint)] {
        let displayNames = Dictionary(uniqueKeysWithValues: graph.directory.buildings.map { ($0.buildingID, $0.name) })
        let floors = Dictionary(uniqueKeysWithValues: graph.floors.map { ($0.floorID, $0.buildingID) })
        let publicRooms = graph.directory.rooms.filter { !$0.isPrivate && $0.suiteParent == nil }
        return graph.nodes.compactMap { node in
            guard node.kind == .entrance, let entranceID = node.refID, let building = node.floorID.flatMap({ floors[$0] }),
                  include(building) else { return nil }
            let near = nearestRoom(to: node, among: publicRooms.filter { $0.floorID == node.floorID }, nodes: nodes)
            return (building, entranceID, "\(displayNames[building] ?? building) entrance\(near.map { " near room \($0.number)" } ?? "")",
                    ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(node: node.nodeID), room: nil))
        }
    }

    /// Used only at a route's selected doorway; nearby doors never advance guidance by themselves.
    public func nearbyEntrance(to point: MapPoint, in buildingID: String, excluding entranceID: String?,
                               within distanceM: Double) -> NearbyEntrance? {
        entrances { $0 == buildingID }.compactMap { entrance in
            guard entrance.entranceID != entranceID,
                  case .nodes(let starts, _) = entrance.endpoint.endpoint.place,
                  let node = starts.first.flatMap({ nodes[$0] }) else { return nil }
            let distance = hypot(point.x - node.x, point.y - node.y)
            return distance <= distanceM
                ? NearbyEntrance(entranceID: entrance.entranceID, label: entrance.label, distanceM: distance) : nil
        }.min { $0.distanceM < $1.distanceM }
    }

    public func isInsideBuilding(_ point: MapPoint, buildingID: String) -> Bool {
        buildingOutlines.first { $0.id == buildingID }?.ring.map { insideOrOnOutline(point, $0) } ?? false
    }

    /// Requiring distance from the outline gives outdoor confirmation a buffer against GPS jitter at the wall.
    public func isOutsideBuilding(_ point: MapPoint, buildingID: String, marginM: Double) -> Bool {
        buildingOutlines.first { $0.id == buildingID }?.ring.map { !nearOutline(point, $0, distanceM: marginM) } ?? false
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
        let owner = parent ?? room
        let entries = doors[owner.roomID] ?? [owner.nodeID]
        return .resolved(ResolvedEndpoint(type: .indoorRoom,
            endpoint: Endpoint(starts: entries, goals: entries, building: nil,
                               isPrivateRoom: room.isPrivate || parent?.isPrivate == true),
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
        // CX-A2: a building with no traced door is reached at the node a person pinned at its main door. Only a building
        // without any marked entrance falls back, so step-free filtering never quietly swaps in an untraced door.
        if entrances(where: { $0 == buildingID }).isEmpty {
            guard let nodeID = building.destinationNodeID, nodes[nodeID] != nil else {
                return .unresolved(.noDestinationData)
            }
            if case .nodes(let starts, _) = origin.place, starts == [nodeID] { return .alreadyThere(buildingID: buildingID) }
            return .resolved(ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(node: nodeID), room: room,
                                              noIndoorDirections: !building.indoorMapped))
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
    // A GPS start needs a reliable reading. For this check, the building boundary counts as indoors.
    public func resolve(fix: LocationFix, constraints: Constraints = Constraints()) -> EndpointResolution {
        guard fix.isAccurate else { return .unresolved(.inaccurateFix) }
        return resolve(fix.point, constraints, inBuilding: insideOrOnOutline)
    }

    public func resolve(point: MapPoint, constraints: Constraints = Constraints()) -> EndpointResolution {
        resolve(point, constraints) { nearOutline($0, $1) }
    }

    /// The general point resolver rejects anything within 10 m of a building, which is wrong for someone walking past
    /// one: about 15% of points along today's outdoor edges would fail. Only a fix inside a footprint needs a picked room here.
    public func resolve(reroutePoint point: MapPoint, constraints: Constraints = Constraints()) -> EndpointResolution {
        resolve(point, constraints, inBuilding: insideOutline)
    }

    private func resolve(_ point: MapPoint, _ constraints: Constraints,
                         inBuilding: (MapPoint, [MapPoint]) -> Bool) -> EndpointResolution {
        guard graph.crs == "EPSG:32617" else { return .unresolved(.unsupportedCRS) }
        guard point.x.isFinite, point.y.isFinite else { return .unresolved(.invalidCoordinates) }
        // Check the original reading before looking for a mapped path. An outdoor start needs a path within 20 metres.
        // Only buildings with rooms to pick: a fix by an unmapped outline (CX-A2) is someone walking past, so it snaps outdoors.
        let nearby = buildingOutlines.compactMap { id, ring, indoorMapped in
            indoorMapped ? ring.flatMap { inBuilding(point, $0) ? id : nil } : nil
        }.sorted()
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
        guard hasBuildingOutlines else { return .unresolved(.outlinesUnavailable) }
        let endpoint = Endpoint(x: point.x, y: point.y, maxSnapDistanceM: 20)
        guard locateOutdoor(endpoint, constraints) != nil else { return .unresolved(.noOutdoorPathNearby) }
        return .resolved(ResolvedEndpoint(type: .outdoorPoint, endpoint: endpoint, room: nil))
    }

    private var hasBuildingOutlines: Bool {
        !buildingOutlines.isEmpty && buildingOutlines.allSatisfy { $0.ring != nil }
    }

    /// Judge the original GPS point before snapping, so indoor GPS drift cannot look like outdoor travel.
    // Points on the boundary also count as indoors. The tiny distance below allows for rounding.
    func outdoorSnap(for point: MapPoint, constraints: Constraints) -> RouteSearch.Location? {
        guard point.x.isFinite, point.y.isFinite, graph.crs == "EPSG:32617", hasBuildingOutlines,
              !buildingOutlines.contains(where: { outline in
                  outline.ring.map { insideOrOnOutline(point, $0) } ?? false
              }) else { return nil }
        let endpoint = Endpoint(x: point.x, y: point.y, maxSnapDistanceM: 20)
        return locateOutdoor(endpoint, constraints)
    }

    private func insideOrOnOutline(_ point: MapPoint, _ ring: [MapPoint]) -> Bool {
        // Allow for rounding in the boundary calculation without adding a GPS start buffer.
        nearOutline(point, ring, distanceM: 1e-8)
    }

    private func locateOutdoor(_ endpoint: Endpoint, _ constraints: Constraints) -> RouteSearch.Location? {
        let filter = Filter(stepFree: constraints.stepFree, minWidthM: constraints.minWidthM,
                            blocked: search.exclusionMask(constraints))
        return search.locate(endpoint, starts: true, filter)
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
