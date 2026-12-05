/// The shared graph (S6): every column of the package's `nodes`, `edges`, `floors` and `vertical_landings` tables
/// (proposal 4.4.1), plus the manifest checksum. Built once per launch and never changed.
public struct MapGraph: Sendable {
    public let nodes: [Node]
    public let edges: [Edge]
    public let floors: [Floor]
    public let landings: [Landing]
    public let directory: MapDirectory
    public let crs: String
    public let checksum: String
    /// Loaded packages have a version. A graph built directly in Swift can leave it nil.
    // The `?` lets a graph created directly in Swift have no package version.
    public let packageVersion: String?

    public init(nodes: [Node], edges: [Edge], floors: [Floor], landings: [Landing], checksum: String,
                directory: MapDirectory = MapDirectory(), crs: String = "EPSG:32617",
                packageVersion: String? = nil) {
        self.nodes = nodes
        self.edges = edges
        self.floors = floors
        self.landings = landings
        self.directory = directory
        self.crs = crs
        self.checksum = checksum
        self.packageVersion = packageVersion
    }
}

public struct Node: Sendable, Hashable {
    public enum Kind: String, Sendable { case junction, attach, room, vertical, connector, entrance, stop }

    public let nodeID: Int
    public let kind: Kind
    public let floorID: String?
    public let level: Double?
    public let x: Double
    public let y: Double
    public let refID: String?

    public init(nodeID: Int, kind: Kind, floorID: String?, level: Double?, x: Double, y: Double, refID: String?) {
        self.nodeID = nodeID
        self.kind = kind
        self.floorID = floorID
        self.level = level
        self.x = x
        self.y = y
        self.refID = refID
    }
}

public struct Edge: Sendable, Hashable {
    public enum Kind: String, Sendable {
        case corridor, lobby, connector, outdoor, entranceLink = "entrance_link", spur, stair, elevator, ramp, transition
    }
    public enum TransitionType: String, Sendable { case connector, entrance, stair, elevator, ramp }
    public enum Access: String, Sendable { case `public`, `private`, service }
    public enum Entry: String, Sendable { case open, cardAccess = "card_access" }

    public let edgeID: Int
    public let fromNode: Int
    public let toNode: Int
    public let kind: Kind
    public let transitionType: TransitionType?
    public let refID: String?
    public let lengthM: Double
    public let access: Access
    public let stepFree: Bool
    public let minClearWidthM: Double?
    public let entry: Entry
    public let covered: Bool
    public let widthM: Double
    public let name: String?
    public let shape: String
    public let startBearingDeg: Double?
    public let endBearingDeg: Double?
    public let exitOnly: Bool

    public init(edgeID: Int, fromNode: Int, toNode: Int, kind: Kind, transitionType: TransitionType?, refID: String?,
                lengthM: Double, access: Access, stepFree: Bool, minClearWidthM: Double?, entry: Entry, covered: Bool,
                widthM: Double, name: String?, shape: String, startBearingDeg: Double?, endBearingDeg: Double?,
                exitOnly: Bool) {
        self.edgeID = edgeID
        self.fromNode = fromNode
        self.toNode = toNode
        self.kind = kind
        self.transitionType = transitionType
        self.refID = refID
        self.lengthM = lengthM
        self.access = access
        self.stepFree = stepFree
        self.minClearWidthM = minClearWidthM
        self.entry = entry
        self.covered = covered
        self.widthM = widthM
        self.name = name
        self.shape = shape
        self.startBearingDeg = startBearingDeg
        self.endBearingDeg = endBearingDeg
        self.exitOnly = exitOnly
    }
}

public struct Floor: Sendable, Hashable {
    public let floorID: String
    public let buildingID: String
    public let label: String
    public let level: Double
    public let floorHeightM: Double
    public let floorplanImage: String
    public let imageLeft: Double
    public let imageBottom: Double
    public let imageRight: Double
    public let imageTop: Double

    public init(floorID: String, buildingID: String, label: String, level: Double, floorHeightM: Double,
                floorplanImage: String, imageLeft: Double, imageBottom: Double, imageRight: Double, imageTop: Double) {
        self.floorID = floorID
        self.buildingID = buildingID
        self.label = label
        self.level = level
        self.floorHeightM = floorHeightM
        self.floorplanImage = floorplanImage
        self.imageLeft = imageLeft
        self.imageBottom = imageBottom
        self.imageRight = imageRight
        self.imageTop = imageTop
    }
}

public struct Landing: Sendable, Hashable {
    public let vlinkID: String
    public let nodeID: Int
    public let level: Double

    public init(vlinkID: String, nodeID: Int, level: Double) {
        self.vlinkID = vlinkID
        self.nodeID = nodeID
        self.level = level
    }
}
