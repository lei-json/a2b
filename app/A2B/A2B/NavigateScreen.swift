import MapStore
import RouteFinder
import SwiftUI

struct NavigateScreen: View {
    private enum RecoverySheet: String, Identifiable {
        case somethingWrong, somewhereElse
        var id: String { rawValue }
    }

    let model: TripModel
    @Binding var panelHeight: CGFloat
    @Binding var bannerHeight: CGFloat
    @State private var recovery: RecoverySheet?
    @State private var confirmsEnd = false
    @State private var showsSteps = false

    var body: some View {
        VStack(spacing: 0) {
            if let session = model.session {
                stepBanner(session)
                Spacer(minLength: 0)
                if case .differentDoor(let entranceID)? = model.message?.action {
                    differentDoorPanel(entranceID)
                } else {
                    panel(session)
                }
            }
        }
        .sheet(item: $recovery) { sheet in
            switch sheet {
            case .somethingWrong: SomethingWrongSheet(model: model) { recovery = nil }
            case .somewhereElse: NavigationStack { SomewhereElseList(model: model) { recovery = nil } }
            }
        }
        // An alert, because iOS 26 shows a confirmation dialog as a popover that hides its cancel button.
        .alert("End this trip?", isPresented: $confirmsEnd) {
            Button("End trip", role: .destructive) { model.endTrip() }
            Button("Keep navigating", role: .cancel) {}
        }
        // Automatic arrival can happen while one is open.
        .onChange(of: model.session?.state) {
            recovery = nil
            confirmsEnd = false
        }
    }

    /// S4i shows while GPS has confirmed the user is off the route and the reroute hasn't landed yet.
    private func isOffRoute(_ session: NavigationSession) -> Bool {
        session.state == .deviated || session.state == .rerouting
    }

    private func stepBanner(_ session: NavigationSession) -> some View {
        let offRoute = isOffRoute(session)
        return Button {
            model.clearMessage()
            withAnimation(.snappy) { showsSteps.toggle() }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Eyebrow(text: offRoute ? "Off route" : "Now").opacity(0.85)
                    Text(offRoute ? "Finding a new route from here…" : session.currentInstruction.text)
                        .font(.system(size: 19, weight: .bold))
                        .multilineTextAlignment(.leading)
                    if !offRoute { stepDetails(session) }
                    if showsSteps { remainingSteps(session) }
                }
                Spacer(minLength: 0)
                Image(systemName: showsSteps ? "chevron.up" : "chevron.right").font(.system(size: 15, weight: .semibold))
                    .padding(.top, 14)
            }
            .foregroundStyle(.white)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bannerGreen, in: .rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        // Only while closed, so opening the list doesn't refit the camera.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !showsSteps { bannerHeight = $0 } }
    }

    @ViewBuilder private func stepDetails(_ session: NavigationSession) -> some View {
        let instruction = session.currentInstruction
        let facts = [instruction.distanceM > 0 ? "\(instruction.distanceM) m" : nil,
                     instruction.floorLabel.map { "Floor \($0)" }].compactMap(\.self)
        if model.isOutdoors, session.remainingInstructions.count > 1 {
            Text("Next: \(session.remainingInstructions[1].text)").font(.footnote.weight(.medium))
        }
        if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.footnote).opacity(0.9) }
        if model.isOutdoors {
            // Refreshes on its own, because no new fix arrives to trigger an update when the signal stops.
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                if model.isWaitingForGPS(at: timeline.date) {
                    Text("Waiting for GPS").font(.footnote.weight(.semibold))
                }
            }
        }
    }

    private func remainingSteps(_ session: NavigationSession) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Divider().overlay(.white.opacity(0.4))
                ForEach(Array(session.remainingInstructions.dropFirst().enumerated()), id: \.offset) { _, step in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(step.text).font(.footnote.weight(.medium)).multilineTextAlignment(.leading)
                        if step.distanceM > 0 { Text("\(step.distanceM) m").font(.caption).opacity(0.8) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 340)
    }

    private func panel(_ session: NavigationSession) -> some View {
        BottomPanel(height: $panelHeight) {
            HStack(alignment: .center) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(session.remainingTimeMS.timeLeftText).font(.system(size: 30, weight: .bold))
                    Text("left · \(session.remainingInstructions.count.stepsLeftText)").font(.subheadline).foregroundStyle(.muted)
                }
                Spacer()
                Button("End trip") {
                    model.clearMessage()
                    confirmsEnd = true
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.danger)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(.softDanger, in: Capsule())
            }
            // Shown as a checkpoint, not a live position, because indoors the app only knows the last step confirmed.
            if !model.isOutdoors, let landmark = session.lastConfirmedLandmark {
                (Text("Last confirmed: ").foregroundStyle(.muted) + Text("near \(landmark.number)").fontWeight(.semibold))
                    .font(.footnote)
            }
            TimelineView(.explicit([model.noticeDeadline])) { timeline in
                if let notice = model.notice(at: timeline.date) { MessageBanner(text: notice, color: .brand) }
            }
            if let message = model.message { messageBanner(message) }
            // Off route, the reroute is already on its way, so the step buttons would only race it.
            if !isOffRoute(session) {
                if model.isOutdoors { outdoorButtons } else { indoorButtons(session) }
            }
            Button("Something wrong?") {
                model.clearMessage()
                recovery = .somethingWrong
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.brand)
            .frame(maxWidth: .infinity)
        }
    }

    /// S4j: GPS puts the user by a door of the destination building that the route doesn't use.
    private func differentDoorPanel(_ entranceID: String) -> some View {
        BottomPanel(height: $panelHeight, showsGrabber: true) {
            Text("Did you go in a different door?").font(.system(size: 22, weight: .bold))
            Text("You're near a door that isn't on your route.").font(.subheadline).foregroundStyle(.muted)
            Button("Yes, reroute from this door") { model.rerouteFromDoor(entranceID) }
                .buttonStyle(PanelButtonStyle(height: CGFloat.routeButtonHeight))
            Button("No, keep my route") { model.keepRouteAtDoor(entranceID) }
                .buttonStyle(PanelButtonStyle(isPrimary: false))
        }
    }

    private func messageBanner(_ message: TripMessage) -> some View {
        let actionTitle: String? = switch message.action {
        case .chooseLocation: "Choose location"
        case .arrive: "I've arrived"
        case .differentDoor, nil: nil
        }
        return MessageBanner(text: message.text, actionTitle: actionTitle, action: {
            switch message.action {
            case .chooseLocation:
                model.clearMessage()
                recovery = .somewhereElse
            case .arrive: model.arrive()
            case .differentDoor, nil: break
            }
        })
    }

    @ViewBuilder private var outdoorButtons: some View {
        // Never on a building trip, which has no indoor leg: it would switch GPS off with no way back.
        if model.hasLaterIndoorLeg {
            Button("I'm inside") { model.goInside() }.buttonStyle(PanelButtonStyle())
        }
        if model.routeEndsOutdoors {
            Button("I've arrived") { model.arrive() }.buttonStyle(PanelButtonStyle())
        }
        Button("Reroute from here") {
            if model.rerouteFromHere() { recovery = .somewhereElse }
        }
        .buttonStyle(PanelButtonStyle(isPrimary: false))
    }

    @ViewBuilder private func indoorButtons(_ session: NavigationSession) -> some View {
        // The only button on the final step, because `advanceStep` throws there.
        if session.isOnFinalStep {
            Button("I've arrived") { model.arrive() }.buttonStyle(PanelButtonStyle())
        } else {
            Button(session.currentInstruction.landmark.map { "I'm near \($0.number)" } ?? "Next step") { model.advanceStep() }
                .buttonStyle(PanelButtonStyle())
            if model.hasLaterOutdoorLeg {
                Button("I'm outside") { model.goOutside() }.buttonStyle(PanelButtonStyle(isPrimary: false))
            }
            if session.offersManualArrival {
                Button("I've arrived") { model.arrive() }
                    .buttonStyle(PanelButtonStyle(isPrimary: false))
            }
        }
    }
}

struct SomethingWrongSheet: View {
    let model: TripModel
    let close: () -> Void

    var body: some View {
        NavigationStack {
            List {
                NavigationLink("Path blocked") { PathBlockedList(model: model, close: close) }
                NavigationLink("I'm lost") { SomewhereElseList(model: model, close: close) }
            }
            .navigationTitle("Something wrong?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", action: close) }
            }
        }
    }
}

/// Takes `close` rather than `dismiss`, which from a pushed list would only pop back to the sheet's root. An indoor reroute
/// ends in the state it began in, so closing on a state change can't cover this.
struct PathBlockedList: View {
    let model: TripModel
    let close: () -> Void

    /// Reporting a step with no edges, such as start or arrive, throws `emptyReport`.
    private var steps: [RouteInstruction] {
        model.session?.remainingInstructions.filter { !$0.edgeOccurrences.isEmpty } ?? []
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Which step is blocked?").font(.system(size: 22, weight: .bold))
                Text("We'll reroute you right away.").font(.footnote).foregroundStyle(.muted)
                    .padding(.top, 2).padding(.bottom, 10)
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    Button {
                        model.reportBlocked(step)
                        close()
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(index + 1)").font(.caption.weight(.bold)).foregroundStyle(.brand)
                                .frame(width: 24, height: 24)
                                .background(.softBrand, in: Circle())
                            Text(step.text).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 12)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
                Button("Cancel", action: close)
                    .buttonStyle(PanelButtonStyle(isPrimary: false))
                    .padding(.top, 12)
            }
            .padding(CGFloat.screenMargin)
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct SomewhereElseList: View {
    let model: TripModel
    let close: () -> Void

    /// Without the destination, because picking it returns `.atDestination`.
    private var rooms: [Room] {
        model.session.map { session in session.routeLandmarks.filter { $0 != session.destination.room } } ?? []
    }

    /// The destination building's doors only. On a building trip every door returns "You're already at your destination".
    private var doors: [(label: String, entranceID: String)] {
        guard let session = model.session, session.destination.type == .indoorRoom,
              let building = session.destination.room?.buildingID else { return [] }
        return model.doors[building] ?? []
    }

    var body: some View {
        List {
            Section("Rooms") {
                ForEach(rooms, id: \.roomID) { room in
                    Button("Room \(room.number)") {
                        model.rerouteFromRoom(room)
                        close()
                    }
                    .foregroundStyle(.ink)
                }
            }
            if !doors.isEmpty {
                Section("Different door") {
                    ForEach(doors, id: \.entranceID) { door in
                        Button(door.label) {
                            model.rerouteFromDoor(door.entranceID)
                            close()
                        }
                        .foregroundStyle(.ink)
                    }
                }
            }
        }
        .navigationTitle("I'm somewhere else")
        .navigationBarTitleDisplayMode(.inline)
    }
}
