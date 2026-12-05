import MapStore
import RouteFinder
import SwiftUI

struct HomeScreen: View {
    let model: TripModel
    @Binding var panelHeight: CGFloat
    @Binding var search: SearchMode?

    var body: some View {
        BottomPanel(height: $panelHeight) {
            Button("Back", systemImage: "chevron.left") { model.chooseStartAgain() }
                .font(.footnote.weight(.medium))
            Button { search = .destination } label: {
                HStack {
                    Image(systemName: "magnifyingglass")
                    Text("Where to?").font(.system(size: 17, weight: .semibold))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(height: CGFloat.routeButtonHeight)
                .background(.controlSurface, in: .rect(cornerRadius: CGFloat.buttonRadius))
            }
            .buttonStyle(.plain)
            startRow
        }
    }

    private var startRow: some View {
        // Refresh at the deadline because a silent GPS feed cannot refresh this row on its own.
        TimelineView(.explicit([model.findingDeadline])) { timeline in
            switch model.startStatus(at: timeline.date) {
            case .finding, .unchosen:
                Text("Finding your location").font(.footnote).foregroundStyle(.muted)
            case .chosen:
                Button { search = .start } label: {
                    HStack(spacing: 4) {
                        Text("From").foregroundStyle(.muted)
                        Text(model.inputs.start?.name ?? "Current location").foregroundStyle(.brand)
                    }
                    .font(.footnote.weight(.medium))
                }
                .buttonStyle(.plain)
            // Show a room button when GPS cannot supply a start, with a reason if we have one.
            case .chooseRoom(let reason):
                if let reason { Text(reason).font(.footnote).foregroundStyle(.warning) }
                Button("Choose a room") { search = .start }
                    .font(.footnote.weight(.semibold))
            }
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
