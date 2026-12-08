import Foundation

public struct MapPoint: Sendable, Hashable, Codable {
    public let x: Double
    public let y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }

    /// Fixed-zone WGS84 UTM series; the application covers a small area near zone 17's central meridian.
    public static func location(latitude: Double, longitude: Double) -> MapPoint? {
        guard latitude.isFinite, longitude.isFinite, (0...84).contains(latitude), (-84 ... -78).contains(longitude) else {
            return nil
        }
        let phi = latitude * .pi / 180
        let lambda = (longitude + 81) * .pi / 180
        let e2 = 0.0066943799901413165
        let ep2 = e2 / (1 - e2)
        let n = 6378137 / sqrt(1 - e2 * pow(sin(phi), 2))
        let t = pow(tan(phi), 2)
        let c = ep2 * pow(cos(phi), 2)
        let a = cos(phi) * lambda
        let e4 = e2 * e2
        let e6 = e4 * e2
        let m = 6378137 * ((1 - e2 / 4 - 3 * e4 / 64 - 5 * e6 / 256) * phi
            - (3 * e2 / 8 + 3 * e4 / 32 + 45 * e6 / 1024) * sin(2 * phi)
            + (15 * e4 / 256 + 45 * e6 / 1024) * sin(4 * phi) - 35 * e6 / 3072 * sin(6 * phi))
        let x = 500000 + 0.9996 * n * (a + (1 - t + c) * pow(a, 3) / 6
            + (5 - 18 * t + t * t + 72 * c - 58 * ep2) * pow(a, 5) / 120)
        let y = 0.9996 * (m + n * tan(phi) * (a * a / 2
            + (5 - t + 9 * c + 4 * c * c) * pow(a, 4) / 24
            + (61 - 58 * t + t * t + 600 * c - 330 * ep2) * pow(a, 6) / 720))
        return MapPoint(x: x, y: y)
    }
}

public func outline(_ text: String?) -> [MapPoint]? {
    guard let text else { return nil }
    let parts = text.split(separator: ";", omittingEmptySubsequences: false)
    var points: [MapPoint] = []
    for part in parts {
        let fields = part.split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, let x = Double(fields[0]), let y = Double(fields[1]), x.isFinite, y.isFinite else {
            return nil
        }
        points.append(MapPoint(x: x, y: y))
    }
    guard points.count >= 4, points.first == points.last else { return nil }
    let origin = points[0]
    let area = zip(points, points.dropFirst()).reduce(0.0) { sum, edge in
        sum + (edge.0.x - origin.x) * (edge.1.y - origin.y) - (edge.1.x - origin.x) * (edge.0.y - origin.y)
    }
    guard area.isFinite, area != 0 else { return nil }
    return points
}

func nearOutline(_ point: MapPoint, _ ring: [MapPoint], distanceM: Double = 10) -> Bool {
    for (a, b) in zip(ring, ring.dropFirst()) {
        let dx = b.x - a.x, dy = b.y - a.y
        let length2 = dx * dx + dy * dy
        let t = length2 == 0 ? 0 : min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / length2))
        if hypot(point.x - a.x - t * dx, point.y - a.y - t * dy) <= distanceM { return true }
    }
    return insideOutline(point, ring)
}

func insideOutline(_ point: MapPoint, _ ring: [MapPoint]) -> Bool {
    var inside = false
    for (a, b) in zip(ring, ring.dropFirst()) where (a.y > point.y) != (b.y > point.y)
        && point.x < a.x + (point.y - a.y) * (b.x - a.x) / (b.y - a.y) {
        inside.toggle()
    }
    return inside
}
