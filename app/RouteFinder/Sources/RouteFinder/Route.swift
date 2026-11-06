import Foundation
import MapStore

/// A stretch of one route on one floor or outdoors (IOPE-3). Consecutive legs of the same mode differ by floor.
public struct RouteLeg: Sendable, Hashable {
    public enum Mode: Sendable, Hashable {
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

/// Why a route exists and what it replaced, which `RoutePath` can't say. Immutable, so a `routeID` always means one
/// fixed record.
public struct Route: Sendable, Hashable {
    public enum Role: String, Sendable {
        case baseline, alternative, reroute
    }

    public enum RerouteReason: String, Sendable {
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
        let instructions = InstructionSynthesizer.instructions(for: path, in: graph, destination: destination)
        return Route(routeID: UUID(), tripID: tripID, path: path, role: role, origin: origin, supersedes: supersedes,
                     rerouteReason: reason, costProfile: path.labels.first ?? .standard,
                     firstLegIsOutdoor: firstKind == .outdoor || firstKind == .entranceLink,
                     legs: legs(of: path, instructions), instructions: instructions,
                     usesExcludedEdges: usesExcludedEdges,
                     packageChecksum: index.checksum, createdAt: now)
    }

    /// Spurs, transitions and stairs count on the floor they lead to, so a crossing starts the new floor's leg.
    private func legs(of path: RoutePath, _ instructions: [RouteInstruction]) -> [RouteLeg] {
        func key(_ occurrence: Int) -> (RouteLeg.Mode, String?) {
            let kind = index.edgeOf[path.halfEdges[occurrence].edgeID].map { index.edges[$0].kind }
            if kind == .outdoor || kind == .entranceLink { return (.outdoor, nil) }
            let to = index.slotOf[path.nodeIDs[occurrence + 1]]
            return (.indoor, to.flatMap { index.floorID[$0] })
        }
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
