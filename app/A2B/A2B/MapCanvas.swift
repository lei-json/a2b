import MapStore
import RouteFinder
import SwiftUI
import UIKit

/// Prepared once at launch, so nothing is parsed or decoded while drawing. All coordinates are map metres (EPSG:32617).
struct MapScene {
    struct Floorplan {
        let image: Image
        let floor: Floor
    }

    let floorplans: [Floorplan]
    /// Every floor's level, including floors with no image, so a step on one still picks its level.
    let levels: [String: Double]
    /// OSM outlines around the mapped buildings, drawn for reference only.
    let buildings: [(label: String?, rings: [[MapPoint]])]
    /// `outdoor` and `entrance_link` edges; without the links, the paths wouldn't connect to the doors.
    let outdoorPaths: [[MapPoint]]
    /// Every edge, because a report can block an indoor one.
    let edgeLines: [Int: [MapPoint]]
    /// Two opposite corners of the whole map.
    let bounds: [MapPoint]

    init(graph: MapGraph) {
        levels = Dictionary(uniqueKeysWithValues: graph.floors.map { ($0.floorID, $0.level) })
        floorplans = graph.floors.compactMap { floor in
            guard let url = floor.floorplanURL, let image = UIImage(contentsOfFile: url.path(percentEncoded: false)) else { return nil }
            return Floorplan(image: Image(uiImage: image.preparingForDisplay() ?? image), floor: floor)
        }
        struct Outline: Decodable {
            let label: String?
            let rings: [[[Double]]]
        }
        let outlines = Bundle.main.url(forResource: "Buildings", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([Outline].self, from: $0) } ?? []
        buildings = outlines.map { outline in
            (outline.label, outline.rings.map { ring in ring.compactMap { $0.count == 2 ? MapPoint(x: $0[0], y: $0[1]) : nil } })
        }
        let lines = graph.edges.map { edge in
            (edge, edge.shape.split(separator: ";").compactMap { pair -> MapPoint? in
                let fields = pair.split(separator: " ").compactMap { Double($0) }
                return fields.count == 2 ? MapPoint(x: fields[0], y: fields[1]) : nil
            })
        }
        edgeLines = Dictionary(uniqueKeysWithValues: lines.map { ($0.0.edgeID, $0.1) })
        outdoorPaths = lines.filter { $0.0.kind == .outdoor || $0.0.kind == .entranceLink }.map(\.1)
        let corners = graph.floors.flatMap { [MapPoint(x: $0.imageLeft, y: $0.imageBottom), MapPoint(x: $0.imageRight, y: $0.imageTop)] }
        let everything = outdoorPaths.flatMap(\.self) + corners
        let xs = everything.map(\.x), ys = everything.map(\.y)
        bounds = [MapPoint(x: xs.min() ?? 0, y: ys.min() ?? 0), MapPoint(x: xs.max() ?? 0, y: ys.max() ?? 0)]
    }
}

/// Which map metre sits at the centre of the view, and how many points one metre takes.
struct MapCamera: Equatable {
    var x: Double
    var y: Double
    var scale: Double

    /// Frames the points inside `visible`, the part of the view the panels leave open. A minimum span, because door and
    /// connector steps can be under 1 m and the start and arrive steps have no geometry.
    static func fit(_ points: [MapPoint], minSpanM: Double, viewport: CGSize, visible: CGRect) -> MapCamera {
        let xs = points.map(\.x), ys = points.map(\.y)
        let (minX, maxX, minY, maxY) = (xs.min() ?? 0, xs.max() ?? 0, ys.min() ?? 0, ys.max() ?? 0)
        let spanX = max(maxX - minX, minSpanM) * 1.15, spanY = max(maxY - minY, minSpanM) * 1.15
        let scale = min(max(visible.width, 1) / spanX, max(visible.height, 1) / spanY)
        return MapCamera(x: (minX + maxX) / 2 - (visible.midX - viewport.width / 2) / scale,
                         y: (minY + maxY) / 2 + (visible.midY - viewport.height / 2) / scale, scale: scale)
    }

    /// Keeps the map metre under the pinch where it is, so the map zooms about the fingers rather than the centre.
    func zoomed(by factor: Double, at anchor: CGPoint, in viewport: CGSize, within scales: ClosedRange<Double>) -> MapCamera {
        let next = min(max(scale * factor, scales.lowerBound), scales.upperBound)
        let dx = anchor.x - viewport.width / 2, dy = anchor.y - viewport.height / 2
        return MapCamera(x: x + dx / scale - dx / next, y: y - dy / scale + dy / next, scale: next)
    }

    /// Screen y grows downward and map y upward, so a drag down moves the camera north.
    func panned(by delta: CGSize) -> MapCamera {
        MapCamera(x: x - delta.width / scale, y: y + delta.height / scale, scale: scale)
    }
}

/// One canvas for outdoors and indoors, with no MapKit. Animatable, so the camera eases between steps instead of jumping.
struct MapCanvas: View, Animatable {
    let scene: MapScene
    var route: Route?
    /// Nil on the Route screen, where nothing has been walked and no step is current.
    var stepIndex: Int?
    var blockedEdges: [Int] = []
    var fix: LocationFix?
    var lastStepMarker: MapPoint?
    var camera: MapCamera

    // `Animatable` isn't main-actor isolated, so a main-actor property, which a view's would be, can't satisfy it.
    nonisolated var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(camera.x, AnimatablePair(camera.y, camera.scale)) }
        set { camera = MapCamera(x: newValue.first, y: newValue.second.first, scale: newValue.second.second) }
    }

    var body: some View {
        Canvas { context, size in
            // Y is flipped in this math and not on the graphics context, which would mirror the images.
            func project(_ point: MapPoint) -> CGPoint {
                CGPoint(x: size.width / 2 + (point.x - camera.x) * camera.scale,
                        y: size.height / 2 - (point.y - camera.y) * camera.scale)
            }
            func stroke(_ lines: [[MapPoint]], _ color: Color, _ width: CGFloat) {
                var path = Path()
                for line in lines where line.count > 1 { path.addLines(line.map(project)) }
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }

            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.mapBackground))
            // Under the floorplans, so Dow and GG Brown still show their interiors.
            var outlines = Path()
            for building in scene.buildings {
                for ring in building.rings where ring.count > 2 { outlines.addLines(ring.map(project)); outlines.closeSubpath() }
            }
            context.fill(outlines, with: .color(.mapBuilding))
            context.stroke(outlines, with: .color(.mapBuildingEdge), lineWidth: 1)
            // Stacked floors share one footprint, so only one level can show (4.2.1). Outdoors it is the level about to be
            // entered; before Go, and outdoors after the last indoor step, the destination's; with no route, the level of
            // the Dow–GG Brown doorway.
            let steps = route?.instructions ?? []
            let ahead = stepIndex.flatMap { steps.indices.contains($0) ? steps[$0...].lazy.compactMap(\.floorID).first : nil }
            let level = (ahead ?? steps.last { $0.floorID != nil }?.floorID).flatMap { scene.levels[$0] } ?? 2
            for plan in scene.floorplans where plan.floor.level == level {
                let corner = project(MapPoint(x: plan.floor.imageLeft, y: plan.floor.imageTop))
                let far = project(MapPoint(x: plan.floor.imageRight, y: plan.floor.imageBottom))
                context.draw(plan.image, in: CGRect(x: corner.x, y: corner.y, width: far.x - corner.x, height: far.y - corner.y))
            }
            // Above the floorplans, which are largely opaque, because some outdoor paths cross their bounds.
            stroke(scene.outdoorPaths, .mapPathEdge, 6)
            stroke(scene.outdoorPaths, .mapPath, 4)
            // Under the route, which must stay readable. Only zoomed out, where they orient someone; zoomed in they would sit on the floorplans' own room labels.
            if camera.scale < 3 {
                for building in scene.buildings {
                    guard let label = building.label, let ring = building.rings.first, !ring.isEmpty else { continue }
                    let center = MapPoint(x: ring.map(\.x).reduce(0, +) / Double(ring.count), y: ring.map(\.y).reduce(0, +) / Double(ring.count))
                    context.draw(Text(label).font(.system(size: 10, weight: .semibold)).foregroundStyle(.muted), at: project(center))
                }
            }
            stroke(blockedEdges.compactMap { scene.edgeLines[$0] }, .danger, 6)
            if let route {
                let current = stepIndex ?? -1
                func lines(_ steps: some Sequence<RouteInstruction>) -> [[MapPoint]] {
                    steps.flatMap(\.edgeOccurrences).map { route.geometry[$0].points }
                }
                stroke(lines(route.instructions.prefix(max(current, 0))), .muted, 5)
                stroke(lines(route.instructions.dropFirst(max(current + 1, 0))), .brand, 5)
                // Last, so a double-back or "Head back" route can't hide it.
                if route.instructions.indices.contains(current) { stroke(lines([route.instructions[current]]), .bannerGreen, 7) }
            }
            if let fix {
                let center = project(fix.point)
                let ring = max(fix.accuracyM * camera.scale, 9)
                context.fill(Path(ellipseIn: CGRect(x: center.x - ring, y: center.y - ring, width: ring * 2, height: ring * 2)), with: .color(.brand.opacity(0.18)))
                dot(in: context, at: center, color: .brand)
            }
            if let lastStepMarker { dot(in: context, at: project(lastStepMarker), color: .bannerGreen) }
        }
    }

    private func dot(in context: GraphicsContext, at center: CGPoint, color: Color) {
        context.fill(Path(ellipseIn: CGRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16)), with: .color(.white))
        context.fill(Path(ellipseIn: CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)), with: .color(color))
    }
}
