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

    /// NAV-3's limit for trusting a fix.
    public var isAccurate: Bool { accuracyM.isFinite && (0...20).contains(accuracyM) }
}

/// Where fixes come from. Both are plain streams, so filming can swap a noisy campus GPS for a saved walk without the
/// session or the UI knowing. The app must declare `NSLocationWhenInUseUsageDescription`.
public enum LocationFeed {
    /// A coordinate outside the map's zone has no map point and is dropped.
    public static func live() -> AsyncStream<LocationFix> {
        AsyncStream { continuation in
            let task = Task {
                // Held for as long as updates run; macOS has no such session, and the package also builds there for tests.
                #if os(iOS)
                let authorization = CLServiceSession(authorization: .whenInUse)
                defer { withExtendedLifetime(authorization) {} }
                #endif
                do {
                    for try await update in CLLocationUpdate.liveUpdates(.otherNavigation) {
                        guard let location = update.location,
                              let point = MapPoint.location(latitude: location.coordinate.latitude,
                                                            longitude: location.coordinate.longitude) else { continue }
                        continuation.yield(LocationFix(point: point, accuracyM: location.horizontalAccuracy, sampledAt: location.timestamp))
                    }
                } catch {}
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Re-stamps each fix as it plays, because NAV-6 refuses a sample that is more than 2 s old.
    public static func replay(_ walk: [LocationFix], speed: Double = 1) -> AsyncStream<LocationFix> {
        AsyncStream { continuation in
            let task = Task {
                var previous = walk.first?.sampledAt
                for fix in walk {
                    if let previous, speed > 0 {
                        try? await Task.sleep(for: .seconds(fix.sampledAt.timeIntervalSince(previous) / speed))
                    }
                    guard !Task.isCancelled else { break }
                    previous = fix.sampledAt
                    continuation.yield(LocationFix(point: fix.point, accuracyM: fix.accuracyM, sampledAt: .now))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// A walk along a route's outdoor legs, one fix a second, for when no recording exists.
    public static func simulatedWalk(along route: Route, startingAt start: Date = .now, speedMPS: Double = 1.4,
                                     accuracyM: Double = 5) -> [LocationFix] {
        let outdoors = route.legs.filter { $0.mode == .outdoor }.flatMap { Array($0.edgeOccurrences) }
        let line = outdoors.flatMap { route.geometry[$0].points }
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
