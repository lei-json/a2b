import CoreLocation
import Foundation

/// One position in map metres. The session never sees CoreLocation, so a recorded or simulated walk is the same input.
public struct LocationFix: Sendable, Hashable, Codable {
    public let point: MapPoint
    public let accuracyM: Double
    public let sampledAt: Date

    public init(point: MapPoint, accuracyM: Double, sampledAt: Date) {
        self.point = point
        self.accuracyM = accuracyM
        self.sampledAt = sampledAt
    }

    // A fix can be up to ten seconds old. In the accuracy check below, `0...20` includes both ends.
    public static let maximumAge: TimeInterval = 10

    /// NAV-3's limit for trusting a fix.
    public var isAccurate: Bool { accuracyM.isFinite && (0...20).contains(accuracyM) }
}

/// What GPS reports. Denied permission and approximate location can never produce a usable fix, so they arrive as
/// `unusable` and the start screen stops waiting at once instead of timing out.
public enum LocationReading: Sendable, Hashable {
    case fix(LocationFix)
    case unusable
}

/// Where fixes come from. Both are plain streams, so filming can swap a noisy campus GPS for a saved walk without the
/// session or the UI knowing. The app must declare `NSLocationWhenInUseUsageDescription`.
extension AsyncStream<LocationReading> {
    /// Invalid coordinates are reported so a GPS start or deviation countdown can stop.
    public static func live() -> Self {
        AsyncStream { continuation in
            let task = Task {
                // Held for as long as updates run; macOS has no such session, and the package also builds there for tests.
                #if os(iOS)
                // Keep the While Using request alive while `for try await` waits for phone updates.
                let authorization = CLServiceSession(authorization: .whenInUse)
                defer { withExtendedLifetime(authorization) {} }
                #endif
                do {
                    for try await update in CLLocationUpdate.liveUpdates(.otherNavigation) {
                        if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted
                            || update.accuracyLimited {
                            continuation.yield(.unusable)
                            continue
                        }
                        guard let location = update.location else { continue }
                        guard let point = MapPoint.location(latitude: location.coordinate.latitude,
                                                            longitude: location.coordinate.longitude) else {
                            continuation.yield(.unusable)
                            continue
                        }
                        continuation.yield(.fix(LocationFix(point: point, accuracyM: location.horizontalAccuracy,
                                                            sampledAt: location.timestamp)))
                    }
                } catch {}
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // Re-stamps each fix as it plays, because NAV-6 refuses a sample that is more than 2 s old.
}

extension Route {
    /// A walk along a route's outdoor legs, one fix a second, for when no recording exists.
    public func simulatedWalk(startingAt start: Date = .now, speedMPS: Double = 1.4, accuracyM: Double = 5) -> [LocationFix] {
        let outdoors = legs.filter { $0.mode == .outdoor }.flatMap { Array($0.edgeOccurrences) }
        let line = outdoors.flatMap { geometry[$0].points }
        var fixes: [LocationFix] = []
        var travelled = 0.0, nextFixAt = 0.0
        for (a, b) in zip(line, line.dropFirst()) {
            let length = hypot(b.x - a.x, b.y - a.y)
            while nextFixAt <= travelled + length, length > 0 {
                let t = (nextFixAt - travelled) / length
                fixes.append(LocationFix(point: MapPoint(x: a.x + t * (b.x - a.x), y: a.y + t * (b.y - a.y)), accuracyM: accuracyM,
                                         sampledAt: start.addingTimeInterval(Double(fixes.count))))
                nextFixAt += speedMPS
            }
            travelled += length
        }
        return fixes
    }
}
