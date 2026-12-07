import MapStore
import RouteFinder
import SwiftUI

struct HomeScreen: View {
    let model: TripModel
    @Binding var panelHeight: CGFloat
    @Binding var search: SearchMode?

    var body: some View {
        // Refresh at the deadline because a silent GPS feed cannot refresh this panel on its own.
        TimelineView(.explicit([model.findingDeadline])) { timeline in
            if case .chooseRoom(let reason) = model.startStatus(at: timeline.date), model.savedTripDestination == nil {
                noLocation(reason)
            } else {
                home(at: timeline.date)
            }
        }
    }

    private func home(at now: Date) -> some View {
        BottomPanel(height: $panelHeight) {
            // A reopened trip has no start chosen yet, so there is nothing to go back to.
            if model.savedTripDestination == nil {
                Button("Back", systemImage: "chevron.left") { model.chooseStartAgain() }
                    .font(.footnote.weight(.medium))
            }
            Button { search = .destination } label: {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.muted)
                    Text("Where to?").font(.system(size: 17, weight: .semibold)).foregroundStyle(.muted)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .frame(height: CGFloat.routeButtonHeight)
                .background(.controlSurface, in: .rect(cornerRadius: CGFloat.buttonRadius))
            }
            .buttonStyle(.plain)
            if let destination = model.savedTripDestination {
                resumeRow(destination)
            } else if model.startStatus(at: now) == .chosen {
                Button { search = .start } label: {
                    HStack(spacing: 4) {
                        Text("From").foregroundStyle(.muted)
                        Text(model.inputs.start?.name ?? "Current location").foregroundStyle(.brand)
                    }
                    .font(.footnote.weight(.medium))
                }
                .buttonStyle(.plain)
            } else {
                Text("Finding your location").font(.footnote).foregroundStyle(.muted)
            }
        }
    }

    /// S1a: a trip left within the last 2 hours. Picking a new destination discards it.
    private func resumeRow(_ destination: String) -> some View {
        Button { model.continueSavedTrip() } label: {
            HStack(spacing: 12) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.system(size: 18, weight: .semibold)).foregroundStyle(.brand)
                    .frame(width: 38, height: 38)
                    .background(.softBrand, in: .rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Resume trip").font(.system(size: 16, weight: .semibold))
                    Text([destination, model.savedTripRemainingMS.map { "\($0.timeLeftText) remaining" }]
                        .compactMap(\.self).joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.muted)
            }
            .padding(12)
            .overlay { RoundedRectangle(cornerRadius: CGFloat.buttonRadius).stroke(Color.line, lineWidth: 1) }
        }
        .buttonStyle(.plain)
    }

    /// S1b: GPS gave no usable start, so a room is the way forward.
    private func noLocation(_ reason: String?) -> some View {
        BottomPanel(height: $panelHeight, showsGrabber: true) {
            Text("We can't find your location").font(.system(size: 22, weight: .bold))
            Text(reason ?? "GPS couldn't find you. Choose the room you're in.")
                .font(.subheadline).foregroundStyle(.muted)
            Button("Choose a room") { search = .start }
                .buttonStyle(PanelButtonStyle(height: CGFloat.routeButtonHeight))
        }
    }
}

/// Search for a destination, and with "Current location" as the first row, the start picker. Both share one filter.
struct SearchSheet: View {
    let model: TripModel
    let mode: SearchMode
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var isFocused: Bool

    private var results: [SearchSuggestion] { model.searchResults(for: query, mode: mode) }

    var body: some View {
        NavigationStack {
            List {
                if mode == .start {
                    Button("Current location") {
                        model.useCurrentLocation()
                        dismiss()
                    }
                }
                ForEach(results, id: \.self) { suggestion in
                    Button { pick(suggestion) } label: { row(suggestion) }
                }
            }
            .listStyle(.plain)
            .overlay {
                if results.isEmpty, !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("No matching rooms").foregroundStyle(.muted)
                }
            }
            .safeAreaInset(edge: .top) {
                TextField(mode == .destination ? "Search rooms or buildings" : "Choose a room", text: $query)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .focused($isFocused)
                    // Picks only when there's one answer. `resolve(text:)` would bypass the filter: "1156" would route to a private room.
                    .onSubmit { if results.count == 1 { pick(results[0]) } }
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .background(.controlSurface, in: .rect(cornerRadius: CGFloat.buttonRadius))
                    .padding(.horizontal, CGFloat.screenMargin)
                    .padding(.bottom, 8)
            }
            .navigationTitle(mode == .destination ? "Where to?" : "Starting point")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .onAppear { isFocused = mode == .destination }
    }

    private func pick(_ suggestion: SearchSuggestion) {
        switch mode {
        case .destination: model.pickDestination(suggestion)
        case .start, .indoorStart: if case .room(let room) = suggestion { model.pickStart(room) }
        }
        dismiss()
    }

    @ViewBuilder private func row(_ suggestion: SearchSuggestion) -> some View {
        switch suggestion {
        case .room(let room):
            VStack(alignment: .leading) {
                Text("Room \(room.number)").foregroundStyle(.ink)
                Text(model.buildingName(room.buildingID)).font(.caption).foregroundStyle(.muted)
            }
        case .building(let building):
            VStack(alignment: .leading) {
                Text(building.name).foregroundStyle(.ink)
                Text("Building").font(.caption).foregroundStyle(.muted)
            }
        case .entrance(let label, _):
            Text(label)
        }
    }
}

/// Asked before anything else, so nobody relies on GPS indoors by accident: indoors goes straight to picking a room.
struct StartScreen: View {
    let model: TripModel
    @Binding var panelHeight: CGFloat
    @Binding var search: SearchMode?

    var body: some View {
        BottomPanel(height: $panelHeight) {
            Text("Where are you starting?").font(.system(size: 22, weight: .bold))
            // Ask GPS for an outdoor start, or let the user name a room when starting indoors.
            choice("Outdoors", detail: "Find me with GPS", systemImage: "sun.max") { model.useCurrentLocation() }
            choice("Indoors", detail: "Choose the room I'm in", systemImage: "building.2") { search = .indoorStart }
        }
    }

    private func choice(_ title: String, detail: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage).font(.system(size: 20, weight: .semibold)).foregroundStyle(.brand)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 17, weight: .semibold))
                    Text(detail).font(.footnote).foregroundStyle(.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.muted)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 64)
            .background(.controlSurface, in: .rect(cornerRadius: CGFloat.buttonRadius))
        }
        .buttonStyle(.plain)
    }
}

struct ArrivalScreen: View {
    let model: TripModel
    @Binding var panelHeight: CGFloat

    var body: some View {
        BottomPanel(height: $panelHeight) {
            Text("You've arrived").font(.system(size: 30, weight: .bold)).foregroundStyle(.success)
            Text(model.inputs.destination?.name ?? "").font(.system(size: 17, weight: .semibold))
            Button("Finish trip") { model.finishTrip() }
                .buttonStyle(PanelButtonStyle(height: CGFloat.routeButtonHeight))
            Button("Not here? Continue directions") { model.undoArrival() }
                .buttonStyle(PanelButtonStyle(isPrimary: false))
        }
    }
}
