import CoreLocation
import Foundation
import MapStore
import RouteFinder
import SwiftUI
import UIKit

@main
struct A2BApp: App {
    // `try?` turns a startup error into an empty value, so the app can still show an error screen.
    @State private var world: (model: TripModel, scene: MapScene)? = {
        let endpoint = Bundle.main.object(forInfoDictionaryKey: "A2BPreferenceProxyURL") as? String
        let interpreter = endpoint.flatMap { URL(string: $0) }.flatMap { PreferenceInterpreter(proxyURL: $0) }
        guard let archive = try? SessionArchive() else { return nil }
        let launch = LaunchOptions()
        // The demo can't wait for rain, so `--rain` stands in a fresh moderate-rain reading (discomfort 0.6) for the NWS one.
        let provider = launch.fakesRain ? WeatherProvider { _, _ in
            WeatherObservation(observedAt: .now, temperatureC: 12, precipKind: .rain, precipIntensity: .moderate,
                               provider: "demo")
        } : .annArborNWS
        guard let model = try? TripModel(launch: launch, weather: CampusWeather(provider: provider),
                                         preferenceInterpreter: interpreter, archive: archive) else { return nil }
        return (model, MapScene(graph: model.graph))
    }()

    var body: some Scene {
        WindowGroup {
            if let world {
                RootView(model: world.model, scene: world.scene)
            } else {
                // The app can do nothing without the map.
                // Offer a recovery step when the app cannot open the map.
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
    @Environment(\.scenePhase) private var scenePhase
    @State private var backgroundLocation: CLBackgroundActivitySession?
    @State private var search: SearchMode?
    @State private var panelHeight: CGFloat = 0
    @State private var bannerHeight: CGFloat = 0
    @State private var layoutSize = CGSize.zero
    @State private var safeArea = EdgeInsets()
    /// Set while the user has pinched or dragged the map; nil follows the trip. Cleared when the framing changes, so a
    /// new step or screen recentres the way navigation apps do.
    @State private var manualCamera: MapCamera?
    /// Gestures report totals since they began, so the last total is kept to apply only what changed.
    @State private var lastMagnification = 1.0
    @State private var lastTranslation = CGSize.zero

    var body: some View {
        layers
            .tint(Color.brand)
            .foregroundStyle(Color.ink)
            .sheet(item: $search) { (mode: SearchMode) in
                SearchSheet(model: model, mode: mode)
            }
            // GPS starts here so it can supply a start before the user chooses a route.
            .task { model.beginLocating() }
            .task { await model.persistGuidancePeriodically() }
            // `initial: true` checks whether background location is needed when this view first appears.
            .task(id: scenePhase) {
                if scenePhase == .active { await model.refreshWeather() }
            }
            .onChange(of: model.needsBackgroundLocation, initial: true) { _, needsLocation in
                // Keep the existing stream eligible for lock-screen updates only during outdoor guidance.
                if needsLocation {
                    backgroundLocation = CLBackgroundActivitySession()
                } else {
                    backgroundLocation?.invalidate()
                    backgroundLocation = nil
                }
            }
            .onChange(of: framingKey) { manualCamera = nil }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { model.persistForSuspension() }
            }
            .onChange(of: model.screen) { _, screen in
                // Keep directions visible while the user walks without tapping.
                UIApplication.shared.isIdleTimerDisabled = screen == .navigate || screen == .arrival
            }
    }

    /// The map under the controls and the current screen, with the measurements its camera needs.
    private var layers: some View {
        // The screen stays the primary view so its panel keeps the safe-area insets; the controls and map draw behind it.
        screen
            // Full size before the map is drawn, so the first measurement is the screen rather than the panel.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .background(alignment: .bottom) { recenterButton }
            .background(alignment: .bottom) { attribution }
            .background { mapLayer }
            // The camera fits the route to the whole screen, safe areas included, so it needs both measurements.
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { layoutSize = $0 }
            .onGeometryChange(for: EdgeInsets.self, of: { $0.safeAreaInsets }) { safeArea = $0 }
    }

    /// Not drawn until the first layout, or the camera would animate in from a zero-sized fit.
    @ViewBuilder private var mapLayer: some View {
        if layoutSize != .zero {
            let viewport = CGSize(width: layoutSize.width + safeArea.leading + safeArea.trailing,
                                  height: layoutSize.height + safeArea.top + safeArea.bottom)
            let top = safeArea.top + (model.screen == .navigate ? bannerHeight + 8 : 8)
            let bottom = safeArea.bottom + panelHeight + 24
            let visible = CGRect(x: 0, y: top, width: viewport.width, height: max(viewport.height - top - bottom, 1))
            map(viewport: viewport, visible: visible)
                .ignoresSafeArea()
                .onTapGesture { model.clearMessage() }
        }
    }

    @ViewBuilder private var recenterButton: some View {
        if manualCamera != nil {
            Button("Recenter", systemImage: "location.fill") { manualCamera = nil }
                .labelStyle(.iconOnly)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(.white, in: Circle())
                .shadow(color: .black.opacity(0.15), radius: 6, y: 1)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, CGFloat.screenMargin)
                .padding(.bottom, panelHeight + 28)
        }
    }

    private var attribution: some View {
        // A SwiftUI overlay above the panel, so the licence text stays visible.
        Text(MapGraph.attribution)
            .font(.system(size: 9))
            .foregroundStyle(.muted)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.white.opacity(0.8), in: Capsule())
            .padding(.bottom, panelHeight + 4)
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
