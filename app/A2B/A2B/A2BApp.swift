import MapStore
import RouteFinder
import SwiftUI
import UIKit

@main
struct A2BApp: App {
    @State private var world: (model: TripModel, scene: MapScene)? = {
        guard let model = try? TripModel() else { return nil }
        return (model, MapScene(graph: model.graph))
    }()

    var body: some Scene {
        WindowGroup {
            if let world {
                RootView(model: world.model, scene: world.scene)
            } else {
                // The app can do nothing without the map.
                ContentUnavailableView("The map couldn't be loaded", systemImage: "map",
                                       description: Text("Reinstall the app and try again."))
            }
        }
    }
}

/// Keeps one canvas under every screen, so the camera animates across screen changes.
struct RootView: View {
    let model: TripModel
    let scene: MapScene
    @State private var search: SearchMode?
    @State private var panelHeight: CGFloat = 0
    @State private var bannerHeight: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let viewport = CGSize(width: geometry.size.width + insets.leading + insets.trailing,
                                  height: geometry.size.height + insets.top + insets.bottom)
            let top = insets.top + (model.screen == .navigate ? bannerHeight + 8 : 8)
            let bottom = insets.bottom + panelHeight + 24
            let visible = CGRect(x: 0, y: top, width: viewport.width, height: max(viewport.height - top - bottom, 1))
            ZStack(alignment: .bottom) {
                map(viewport: viewport, visible: visible)
                    .ignoresSafeArea()
                    .onTapGesture { model.clearMessage() }
                // A SwiftUI overlay above the panel, so the licence text stays visible.
                Text(BundledMap.attribution)
                    .font(.system(size: 9))
                    .foregroundStyle(.muted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.8), in: Capsule())
                    .padding(.bottom, panelHeight + 4)
                screen
            }
        }
        .tint(Color.brand)
        .foregroundStyle(Color.ink)
        .sheet(item: $search) { (mode: SearchMode) in
            SearchSheet(model: model, mode: mode)
        }
        .task { model.beginLocating() }
        .onChange(of: model.screen) { _, screen in
            // The outdoor part has no taps, and a locked phone would stop GPS.
            UIApplication.shared.isIdleTimerDisabled = screen == .navigate || screen == .arrival
        }
    }

    @ViewBuilder private var screen: some View {
        switch model.screen {
        case .home: HomeScreen(model: model, panelHeight: $panelHeight, search: $search)
        case .route: RouteScreen(model: model, panelHeight: $panelHeight, search: $search)
        case .navigate: NavigateScreen(model: model, panelHeight: $panelHeight, bannerHeight: $bannerHeight)
        case .arrival: ArrivalScreen(model: model, panelHeight: $panelHeight)
        }
    }

    private func map(viewport: CGSize, visible: CGRect) -> some View {
        let session = model.session
        let guiding = model.screen == .navigate || model.screen == .arrival
        let framed = framing(guiding: guiding)
        let camera = MapCamera.fit(framed.points, minSpanM: framed.minSpanM, viewport: viewport, visible: visible)
        return MapCanvas(scene: scene, route: session?.activeRoute, stepIndex: guiding ? session?.stepIndex : nil,
                         blockedEdges: session?.constraints.excludedEdges ?? [],
                         fix: guiding && !model.isOutdoors ? nil : model.latestFix,
                         lastStepMarker: guiding && !model.isOutdoors ? session.map(lastCompletedPoint) : nil,
                         camera: camera)
            .animation(.easeInOut(duration: 0.6), value: camera)
    }

    /// Home fits the whole map, Route the whole route, and Navigate the current and next steps. The whole map is about
    /// 540 × 404 m, so the floorplan only becomes readable once Navigate zooms in.
    private func framing(guiding: Bool) -> (points: [MapPoint], minSpanM: Double) {
        guard let session = model.session else { return (scene.bounds, 0) }
        let route = session.activeRoute
        guard guiding else { return (route.geometry.flatMap(\.points), 40) }
        let steps = session.remainingInstructions.prefix(2)
        let points = steps.flatMap(\.edgeOccurrences).flatMap { route.geometry[$0].points }
        return (points.isEmpty ? [lastCompletedPoint(session)] : points, 40)
    }

    private func lastCompletedPoint(_ session: NavigationSession) -> MapPoint {
        let route = session.activeRoute
        let done = route.instructions[..<session.stepIndex].last { !$0.edgeOccurrences.isEmpty }
        return done?.edgeOccurrences.last.flatMap { route.geometry[$0].points.last } ?? route.path.originPoint
    }
}
