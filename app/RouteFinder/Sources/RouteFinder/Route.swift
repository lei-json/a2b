import Foundation
import MapStore

/// A stretch of one route on one floor or outdoors (IOPE-3). Consecutive legs of the same mode differ by floor.
public struct RouteLeg: Sendable, Hashable, Codable {
    public enum Mode: Sendable, Hashable, Codable {
        case outdoor, indoor
    }

    public let mode: Mode
    /// Nil outdoors.
    public let floorID: String?
    /// Into the route's half-edges; legs cover them exactly, in order.
    public let edgeOccurrences: Range<Int>
    /// A step belongs to the leg it ends on, so "Enter" belongs to the indoor leg it leads into.
    public let instructions: Range<Int>
    public let timeMS: Int
    public let distanceMM: Int
}

/// One half-edge as a line to draw, in map metres. Clipped where GPS snapping split the edge, so a route drawn from an
/// outdoor start begins at the start rather than at the far end of the path it landed on.
public struct RouteSegment: Sendable, Hashable, Codable {
    public let edgeOccurrence: Int
    /// Nil outdoors.
    public let floorID: String?
    public let points: [MapPoint]
}

/// Why a route exists and what it replaced, which `RoutePath` can't say. Immutable, so a `routeID` always means one
/// fixed record.
public struct Route: Sendable, Hashable, Codable {
    public enum Role: String, Sendable, Codable {
        case baseline, alternative, reroute
    }

    public enum RerouteReason: String, Sendable, Codable {
        case offRoute = "off_route"
        case userRequest = "user_request"
        case exclusionAdded = "exclusion_added"
        case differentEntrance = "different_entrance"
    }

    /// New per record, even when the path repeats.
    public let routeID: UUID
    public let tripID: UUID
    public let path: RoutePath
    public let role: Role
    /// A plain `Endpoint`, because a door origin has no `EndpointType`.
    public let origin: Endpoint
    public let supersedes: UUID?
    public let rerouteReason: RerouteReason?
    /// The search that first found the path.
    public let costProfile: SearchLabel
    public let firstLegIsOutdoor: Bool
    public let legs: [RouteLeg]
    public let instructions: [RouteInstruction]
    public let geometry: [RouteSegment]
    /// True on a walk out of a blocked span, so a caller can say "head back the way you came" rather than present it as
    /// an ordinary route. `RouteMetrics` and the labels look the same either way.
    public let usesExcludedEdges: Bool
    /// Stands in for `package_version` until VCN-5 exposes the version string.
    public let packageChecksum: String
    public let createdAt: Date

    /// What "Passage blocked" reports for a step. The IDs are a report's input and are never shown.
    public func edgeIDs(of instruction: RouteInstruction) -> [Int] {
        instruction.edgeOccurrences.map { path.halfEdges[$0].edgeID }
    }

    /// Metres from a point to the nearest of these half-edges, and which one.
    func nearestEdge(to point: MapPoint, in occurrences: Range<Int>) -> (distanceM: Double, occurrence: Int)? {
        geometry[occurrences].compactMap { segment -> (distanceM: Double, occurrence: Int)? in
            zip(segment.points, segment.points.dropFirst()).map { distance(point, $0) }.min().map { ($0, segment.edgeOccurrence) }
        }.min { $0.distanceM < $1.distanceM }
    }

    func leg(atStep step: Int) -> RouteLeg {
        legs.first { $0.instructions.contains(step) } ?? legs[legs.count - 1]
    }
}

extension RouteSearch {
    /// Internal with `Route`'s initializer, so only the Route Finder makes routes. The kinds match `outdoorTimeMS`, but
    /// a covered path still counts here: it is sheltered, yet it is still an outdoor leg to guide.
    func makeRoute(_ path: RoutePath, tripID: UUID, role: Route.Role, origin: Endpoint, destination: Room?,
                   supersedes: UUID? = nil, reason: Route.RerouteReason? = nil, usesExcludedEdges: Bool = false,
                   now: Date) -> Route {
        let firstKind = path.halfEdges.first.flatMap { index.edgeOf[$0.edgeID] }.map { index.edges[$0].kind }
        let instructions = path.instructions(in: graph, destination: destination)
        return Route(routeID: UUID(), tripID: tripID, path: path, role: role, origin: origin, supersedes: supersedes,
                     rerouteReason: reason, costProfile: path.labels.first ?? .standard,
                     firstLegIsOutdoor: firstKind == .outdoor || firstKind == .entranceLink,
                     legs: legs(of: path, instructions), instructions: instructions, geometry: geometry(of: path),
                     usesExcludedEdges: usesExcludedEdges,
                     packageChecksum: index.checksum, createdAt: now)
    }

    /// Spurs, transitions and stairs count on the floor they lead to, so a crossing starts the new floor's leg.
    private func key(_ path: RoutePath, _ occurrence: Int) -> (RouteLeg.Mode, String?) {
        let kind = index.edgeOf[path.halfEdges[occurrence].edgeID].map { index.edges[$0].kind }
        if kind == .outdoor || kind == .entranceLink { return (.outdoor, nil) }
        let to = index.slotOf[path.nodeIDs[occurrence + 1]]
        return (.indoor, to.flatMap { index.floorID[$0] })
    }

    /// Temporary nodes exist only at a route's ends, so the two stored end points are all the clipping needs.
    private func geometry(of path: RoutePath) -> [RouteSegment] {
        let edges = Dictionary(uniqueKeysWithValues: graph.edges.map { ($0.edgeID, $0) })
        return path.halfEdges.indices.map { occurrence in
            let half = path.halfEdges[occurrence]
            let shape = edges[half.edgeID].map { edge in
                edge.shape.split(separator: ";").compactMap { pair -> MapPoint? in
                    let fields = pair.split(separator: " ").compactMap { Double($0) }
                    return fields.count == 2 ? MapPoint(x: fields[0], y: fields[1]) : nil
                }
            } ?? []
            var points = half.forward ? shape : shape.reversed()
            if path.nodeIDs[occurrence] < 0 {
                let cut = nearestSegment(on: points, to: path.originPoint)
                points = [path.originPoint] + points[(cut + 1)...]
            }
            if path.nodeIDs[occurrence + 1] < 0 {
                let cut = nearestSegment(on: points, to: path.destinationPoint)
                points = points[...cut] + [path.destinationPoint]
            }
            return RouteSegment(edgeOccurrence: occurrence, floorID: key(path, occurrence).1, points: points)
        }
    }

    private func legs(of path: RoutePath, _ instructions: [RouteInstruction]) -> [RouteLeg] {
        func key(_ occurrence: Int) -> (RouteLeg.Mode, String?) { self.key(path, occurrence) }
        var spans: [(mode: RouteLeg.Mode, floorID: String?, occurrences: Range<Int>)] = []
        for occurrence in path.halfEdges.indices {
            let (mode, floorID) = key(occurrence)
            if let last = spans.last, last.mode == mode, last.floorID == floorID {
                spans[spans.count - 1].occurrences = last.occurrences.lowerBound..<(occurrence + 1)
            } else {
                spans.append((mode, floorID, occurrence..<(occurrence + 1)))
            }
        }
        var nextStep = 0
        return spans.enumerated().map { position, span in
            let lastOwned = instructions.lastIndex { $0.edgeOccurrences.last.map(span.occurrences.contains) ?? false }
            let end = position == spans.count - 1 ? instructions.count : lastOwned.map { $0 + 1 } ?? nextStep
            defer { nextStep = end }
            return RouteLeg(mode: span.mode, floorID: span.floorID, edgeOccurrences: span.occurrences,
                            instructions: nextStep..<end,
                            timeMS: span.occurrences.reduce(0) { $0 + path.segmentTimesMS[$1] },
                            distanceMM: span.occurrences.reduce(0) { $0 + path.segmentLengthsMM[$1] })
        }
    }
}

/// The index of the line piece nearest a point; `points[index]` starts it.
func nearestSegment(on points: [MapPoint], to point: MapPoint) -> Int {
    zip(points, points.dropFirst()).enumerated().min { distance(point, $0.element) < distance(point, $1.element) }?.offset ?? 0
}

/// Point-to-piece distance, the same projection GPS snapping uses.
func distance(_ point: MapPoint, _ piece: (MapPoint, MapPoint)) -> Double {
    let (a, b) = piece
    let (dx, dy) = (b.x - a.x, b.y - a.y)
    let squared = dx * dx + dy * dy
    let t = squared == 0 ? 0 : min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / squared, 0), 1)
    return hypot(point.x - a.x - t * dx, point.y - a.y - t * dy)
}
