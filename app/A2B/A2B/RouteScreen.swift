import MapStore
import RouteFinder
import SwiftUI

struct RouteScreen: View {
    let model: TripModel
    @Binding var panelHeight: CGFloat
    @Binding var search: SearchMode?
    /// Held here only and never sent to `Preference`: it would turn one Fastest option into three.
    @State private var avoidsStairs = false
    @State private var showsPreferences = false

    var body: some View {
        BottomPanel(height: $panelHeight) {
            Button("Back to Home", systemImage: "chevron.left") { model.backToHome() }
                .font(.footnote.weight(.medium))
            places
            summary
            presets
            optionList
            if let text = model.planMessage ?? model.message?.text { MessageBanner(text: text) }
            // With no session the first plan failed or has no start, so the way out has to be on screen.
            if model.session == nil, !(model.isPlanning && model.inputs.start != nil) { startPrompt }
            preferencesButton
            Button("Go") { model.go() }
                .buttonStyle(PanelButtonStyle(height: CGFloat.routeButtonHeight))
                .disabled(!model.canGo)
        }
        .task(id: model.planRequest) { await model.plan() }
        .sheet(isPresented: $showsPreferences) {
            PreferencesSheet(model: model,
                             wheelchair: Binding(get: { model.inputs.wheelchair }, set: { model.setWheelchair($0) }),
                             avoidsStairs: $avoidsStairs)
                .presentationDetents([.medium])
        }
    }

    /// Filled, outlined and with a chevron, because plain text here read as a label. It names the active setting, so a
    /// changed route has a visible cause.
    private var preferencesButton: some View {
        Button { showsPreferences = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                Text(model.inputs.wheelchair ? "Preferences · Wheelchair accessible" : "Preferences")
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.brand)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(.softBrand, in: .rect(cornerRadius: CGFloat.buttonRadius))
            .overlay { RoundedRectangle(cornerRadius: CGFloat.buttonRadius).stroke(Color.brand.opacity(0.35), lineWidth: 1) }
        }
        .buttonStyle(.plain)
    }

    private var places: some View {
        VStack(alignment: .leading, spacing: 4) {
            placeRow("From", model.inputs.start?.name ?? "Choose a start") { search = .start }
            placeRow("To", model.inputs.destination?.name ?? "") { search = .destination }
        }
    }

    private func placeRow(_ label: String, _ value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(label).foregroundStyle(.muted).frame(width: 40, alignment: .leading)
                Text(value).fontWeight(.semibold)
                Spacer()
            }
            .font(.subheadline)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var summary: some View {
        if let route = model.session?.activeRoute {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(route.path.metrics.timeMS.clockText).font(.system(size: 40, weight: .bold))
                Text("\(route.path.metrics.outdoorTimeMS.clockText) outside").font(.subheadline).foregroundStyle(.muted)
            }
        }
    }

    private var presets: some View {
        HStack(spacing: 6) {
            ForEach(TripModel.presets, id: \.preset) { entry in
                let isSelected = model.inputs.preference?.preset == entry.preset
                Button(entry.title) { model.setPreset(entry.preset) }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isSelected ? .brand : .ink)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(isSelected ? .softBrand : .controlSurface, in: .rect(cornerRadius: CGFloat.optionRadius))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
    }

    private var optionList: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(model.options, id: \.route.routeID) { option in
                    optionRow(option)
                }
            }
        }
        .frame(maxHeight: 190)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func optionRow(_ option: NavigationSession.RankedRoute) -> some View {
        let metrics = option.route.path.metrics
        let isSelected = model.session?.selectedPathID == option.route.path.pathID
        return Button { model.selectOption(option.route.path.pathID) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(metrics.timeMS.clockText).font(.subheadline.weight(.bold))
                    Text("\(metrics.outdoorTimeMS.clockText) outside").font(.caption).foregroundStyle(.muted)
                    Spacer()
                }
                if let explanation = option.explanation {
                    Text(explanation).font(.caption).foregroundStyle(.muted).multilineTextAlignment(.leading)
                }
                if !model.isWheelchairAccessible(option.route) {
                    Text("Not wheelchair accessible").font(.caption.weight(.semibold)).foregroundStyle(.warning)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? .softBrand : .white, in: .rect(cornerRadius: CGFloat.optionRadius))
            .overlay {
                RoundedRectangle(cornerRadius: CGFloat.optionRadius).stroke(isSelected ? .brand : .line, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    private var startPrompt: some View {
        TimelineView(.explicit([model.findingDeadline])) { timeline in
            HStack {
                Text(model.startPrompt(at: timeline.date) ?? "").font(.footnote).foregroundStyle(.muted)
                Spacer()
                Button(model.inputs.start == nil && model.startStatus(at: timeline.date) == .finding ? "Choose a start" : "Change start") {
                    search = .start
                }
                .font(.footnote.weight(.semibold))
            }
        }
    }
}

struct PreferencesSheet: View {
    let model: TripModel
    @Binding var wheelchair: Bool
    @Binding var avoidsStairs: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var preferenceText = ""

    var body: some View {
        NavigationStack {
            Form {
                if model.canInterpretPreference {
                    Section("For this trip") {
                        TextField("Describe a route preference", text: $preferenceText)
                            .submitLabel(.go)
                            .onSubmit(applyPreference)
                        Button("Apply preference", action: applyPreference)
                            .disabled(!canApplyPreference)
                        if model.isInterpretingPreference {
                            ProgressView("Interpreting preference")
                        } else if let message = model.preferenceMessage {
                            Text(message)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle("Wheelchair accessible", isOn: $wheelchair)
                Button("Avoid stairs") { avoidsStairs.toggle() }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(avoidsStairs ? Color.brand : .ink)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(avoidsStairs ? Color.softBrand : .controlSurface, in: Capsule())
                    .buttonStyle(.plain)
            }
            .navigationTitle("Preferences")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private var canApplyPreference: Bool {
        !model.isInterpretingPreference && !preferenceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func applyPreference() {
        guard canApplyPreference else { return }
        let text = preferenceText
        Task { await model.interpretPreference(text) }
    }
}
