/// The shared graph (S6): every column of the package's `nodes`, `edges`, `floors` and `vertical_landings` tables
/// (proposal 4.4.1), plus the manifest checksum. Built once per launch and never changed.
public struct MapGraph: Sendable {
    public var nodes: [Node]
    public var edges: [Edge]
    public var floors: [Floor]
    public var landings: [Landing]
    public var checksum: String

    public init(nodes: [Node], edges: [Edge], floors: [Floor], landings: [Landing], checksum: String) {
        self.nodes = nodes
        self.edges = edges
        self.floors = floors
        self.landings = landings
        self.checksum = checksum
    }
}

public struct Node: Sendable, Hashable {
    public enum Kind: String, Sendable { case junction, attach, room, vertical, connector, entrance, stop }

    public var nodeID: Int
    public var kind: Kind
    public var floorID: String?
    public var level: Double?
    public var x: Double
    public var y: Double
    public var refID: String?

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

    public var edgeID: Int
    public var fromNode: Int
    public var toNode: Int
    public var kind: Kind
    public var transitionType: TransitionType?
    public var refID: String?
    public var lengthM: Double
    public var access: Access
    public var stepFree: Bool
    public var minClearWidthM: Double?
    public var entry: Entry
    public var covered: Bool
    public var widthM: Double
    public var name: String?
    public var shape: String
    public var startBearingDeg: Double?
    public var endBearingDeg: Double?
    public var exitOnly: Bool

    public init(edgeID: Int, fromNode: Int, toNode: Int, kind: Kind, transitionType: TransitionType? = nil,
                refID: String? = nil, lengthM: Double, access: Access = .public, stepFree: Bool = true,
                minClearWidthM: Double? = nil, entry: Entry = .open, covered: Bool = true, widthM: Double = 2.5,
                name: String? = nil, shape: String, startBearingDeg: Double? = nil, endBearingDeg: Double? = nil,
                exitOnly: Bool = false) {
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
    public var floorID: String
    public var buildingID: String
    public var label: String
    public var level: Double
    public var floorHeightM: Double
    public var floorplanImage: String
    public var imageLeft: Double
    public var imageBottom: Double
    public var imageRight: Double
    public var imageTop: Double

    public init(floorID: String, buildingID: String, label: String, level: Double, floorHeightM: Double = 4,
                floorplanImage: String = "", imageLeft: Double = 0, imageBottom: Double = 0, imageRight: Double = 0,
                imageTop: Double = 0) {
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
    public var vlinkID: String
    public var nodeID: Int
    public var level: Double

    public init(vlinkID: String, nodeID: Int, level: Double) {
        self.vlinkID = vlinkID
        self.nodeID = nodeID
        self.level = level
    }
}
