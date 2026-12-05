public struct MapDirectory: Sendable {
    public let buildings: [Building]
    public let names: [BuildingName]
    public let rooms: [Room]
    public let aliases: [RoomAlias]

    public init(buildings: [Building] = [], names: [BuildingName] = [], rooms: [Room] = [], aliases: [RoomAlias] = []) {
        self.buildings = buildings
        self.names = names
        self.rooms = rooms
        self.aliases = aliases
    }
}

public struct Building: Sendable, Hashable {
    public let buildingID: String
    public let name: String
    public let footprint: String?
    public let indoorMapped: Bool
    public let destinationNodeID: Int?

    public init(buildingID: String, name: String, footprint: String?, indoorMapped: Bool, destinationNodeID: Int? = nil) {
        self.buildingID = buildingID
        self.name = name
        self.footprint = footprint
        self.indoorMapped = indoorMapped
        self.destinationNodeID = destinationNodeID
    }
}

public struct BuildingName: Sendable, Hashable {
    public let key: String
    public let buildingID: String
    public init(key: String, buildingID: String) { self.key = key; self.buildingID = buildingID }
}

public struct RoomAlias: Sendable, Hashable {
    public let key: String
    public let roomID: String
    public init(key: String, roomID: String) { self.key = key; self.roomID = roomID }
}

public struct Room: Sendable, Hashable, Codable {
    public let roomID: String
    public let buildingID: String
    public let floorID: String
    public let number: String
    public let nodeID: Int
    public let isPrivate: Bool
    public let suiteParent: String?

    public init(roomID: String, buildingID: String, floorID: String, number: String, nodeID: Int,
                isPrivate: Bool = false, suiteParent: String? = nil) {
        self.roomID = roomID
        self.buildingID = buildingID
        self.floorID = floorID
        self.number = number
        self.nodeID = nodeID
        self.isPrivate = isPrivate
        self.suiteParent = suiteParent
    }
}
