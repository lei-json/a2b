import Foundation

/// Why a route exists and what it replaced, which `RoutePath` can't say. Immutable, so a `routeID` always means one
/// fixed record. IOPE-3 adds legs and the remaining metrics; IOPE-4 adds instructions.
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
    /// True on a walk out of a blocked span, so a caller can say "head back the way you came" rather than present it as
    /// an ordinary route. `RouteMetrics` and the labels look the same either way.
    public let usesExcludedEdges: Bool
    /// Stands in for `package_version` until VCN-5 exposes the version string.
    public let packageChecksum: String
    public let createdAt: Date
}

extension RouteSearch {
    /// Internal with `Route`'s initializer, so only the Route Finder makes routes. The kinds match `outdoorTimeMS`, but
    /// a covered path still counts here: it is sheltered, yet it is still an outdoor leg to guide.
    func makeRoute(_ path: RoutePath, tripID: UUID, role: Route.Role, origin: Endpoint, supersedes: UUID? = nil,
                   reason: Route.RerouteReason? = nil, usesExcludedEdges: Bool = false, now: Date) -> Route {
        let firstKind = path.halfEdges.first.flatMap { index.edgeOf[$0.edgeID] }.map { index.edges[$0].kind }
        return Route(routeID: UUID(), tripID: tripID, path: path, role: role, origin: origin, supersedes: supersedes,
                     rerouteReason: reason, costProfile: path.labels.first ?? .standard,
                     firstLegIsOutdoor: firstKind == .outdoor || firstKind == .entranceLink,
                     usesExcludedEdges: usesExcludedEdges,
                     packageChecksum: index.checksum, createdAt: now)
    }
}
