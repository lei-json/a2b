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
    /// Set while the user has pinched or dragged the map; nil follows the trip. Cleared when the framing changes, so a
    /// new step or screen recentres the way navigation apps do.
    @State private var manualCamera: MapCamera?
    /// Gestures report totals since they began, so the last total is kept to apply only what changed.
    @State private var lastMagnification = 1.0
    @State private var lastTranslation = CGSize.zero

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
                if manualCamera != nil {
                    Button("Recenter", systemImage: "location.fill") { manualCamera = nil }
                        .labelStyle(.iconOnly)
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .background(.white, in: Circle())
                        .shadow(color: .black.opacity(0.15), radius: 6, y: 1)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, Layout.screenMargin)
                        .padding(.bottom, panelHeight + 28)
                }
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
        .onChange(of: framingKey) { manualCamera = nil }
        .onChange(of: model.screen) { _, screen in
            // The outdoor part has no taps, and a locked phone would stop GPS.
            UIApplication.shared.isIdleTimerDisabled = screen == .navigate || screen == .arrival
        }
    }

    @ViewBuilder private var screen: some View {
        switch model.screen {
        case .start: StartScreen(model: model, panelHeight: $panelHeight, search: $search)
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
        let following = MapCamera.fit(framed.points, minSpanM: framed.minSpanM, viewport: viewport, visible: visible)
        let camera = manualCamera ?? following
        // From the whole map, a little further out, to about a door's width filling the screen.
        let scales = MapCamera.fit(scene.bounds, minSpanM: 0, viewport: viewport, visible: visible).scale * 0.8...60
        let pinch = MagnifyGesture()
            .onChanged { value in
                manualCamera = (manualCamera ?? following).zoomed(by: value.magnification / lastMagnification,
                                                                  at: value.startLocation, in: viewport, within: scales)
                lastMagnification = value.magnification
            }
            .onEnded { _ in lastMagnification = 1 }
        let drag = DragGesture(minimumDistance: 8)
            .onChanged { value in
                manualCamera = (manualCamera ?? following).panned(by: CGSize(width: value.translation.width - lastTranslation.width,
                                                                             height: value.translation.height - lastTranslation.height))
                lastTranslation = value.translation
            }
            .onEnded { _ in lastTranslation = .zero }
        return MapCanvas(scene: scene, route: session?.activeRoute, stepIndex: guiding ? session?.stepIndex : nil,
                         blockedEdges: session?.constraints.excludedEdges ?? [],
                         fix: guiding && !model.isOutdoors ? nil : model.latestFix,
                         lastStepMarker: guiding && !model.isOutdoors ? session.map(lastCompletedPoint) : nil,
                         camera: camera)
            // Not while a finger moves the map, where easing would lag behind it.
            .animation(manualCamera == nil ? .easeInOut(duration: 0.6) : nil, value: camera)
            .gesture(pinch.simultaneously(with: drag))
    }

    private var framingKey: String {
        "\(model.screen)-\(model.session?.stepIndex ?? -1)-\(model.session?.activeRoute.routeID.uuidString ?? "")"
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
