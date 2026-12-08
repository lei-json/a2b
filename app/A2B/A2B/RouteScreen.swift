import MapStore
import RouteFinder
import SwiftUI

struct RouteScreen: View {
    let model: TripModel
    @Binding var panelHeight: CGFloat
    @Binding var search: SearchMode?
    /// Held here only and never sent to `Preference`: it would turn one Fastest option into three.
    @State private var showsPreferences = false

    var body: some View {
        Group {
            // S3c: a plan failed with a start chosen, so the way out is a different start or destination.
            if let failure = model.planMessage, model.inputs.start != nil, !model.isPlanning {
                failurePanel(failure)
            } else {
                routePanel
            }
        }
        .task(id: model.planRequest) { await model.plan() }
        .sheet(isPresented: $showsPreferences) {
            PreferencesSheet(model: model,
                             wheelchair: Binding(get: { model.inputs.wheelchair }, set: { model.setWheelchair($0) }))
                .presentationDetents([.medium, .large])
        }
    }

    private var routePanel: some View {
        BottomPanel(height: $panelHeight, showsGrabber: true) {
            Button("Back to Home", systemImage: "chevron.left") { model.backToHome() }
                .font(.footnote.weight(.medium))
            summary
            presets
            optionList
            preferenceStatus
            if let text = model.planMessage ?? model.message?.text { MessageBanner(text: text) }
            // With no session the first plan failed or has no start, so the way out has to be on screen.
            if model.session == nil, !(model.isPlanning && model.inputs.start != nil) { startPrompt }
            places
            preferencesButton
            Button("Go") { model.go() }
                .buttonStyle(PanelButtonStyle(height: CGFloat.routeButtonHeight))
                .disabled(!model.canGo)
        }
    }

    private func failurePanel(_ failure: String) -> some View {
        BottomPanel(height: $panelHeight, showsGrabber: true) {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 26, weight: .semibold))
                Text(failure).font(.system(size: 17, weight: .semibold)).multilineTextAlignment(.center)
            }
            .foregroundStyle(.danger)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
            HStack(spacing: 10) {
                Button("Change start") { search = .start }
                    .buttonStyle(PanelButtonStyle())
                Button("Change destination") { search = .destination }
                    .buttonStyle(PanelButtonStyle())
            }
            // A failed replan keeps the previous route, so it can be shown again instead of starting over.
            Group {
                if model.session != nil {
                    Button("Back to route") { model.clearPlanMessage() }
                } else {
                    Button("Back to Home") { model.backToHome() }
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.muted)
            .frame(maxWidth: .infinity)
        }
    }

    /// Filled, outlined and with a chevron, because plain text here read as a label. It names the active setting, so a
    /// changed route has a visible cause.
    private var preferencesButton: some View {
        let active = [model.typedPreferenceLabel, model.inputs.wheelchair ? "Wheelchair accessible" : nil].compactMap(\.self)
        return Button { showsPreferences = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                Text((["Preferences"] + active).joined(separator: " · ")).lineLimit(1)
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
        VStack(spacing: 0) {
            placeRow("Start", model.inputs.start?.name ?? "Choose a start", systemImage: "circle.circle") { search = .start }
            Divider().padding(.leading, 44)
            placeRow("Destination", model.inputs.destination?.name ?? "", systemImage: "mappin.and.ellipse") {
                search = .destination
            }
        }
        .overlay { RoundedRectangle(cornerRadius: CGFloat.buttonRadius).stroke(Color.line, lineWidth: 1) }
    }

    private func placeRow(_ label: String, _ value: String, systemImage: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage).font(.system(size: 15, weight: .semibold)).foregroundStyle(.brand)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Eyebrow(text: label).foregroundStyle(.muted)
                    Text(value).font(.subheadline.weight(.semibold))
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.muted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var summary: some View {
        if let route = model.session?.activeRoute {
            let metrics = route.path.metrics
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(metrics.timeMS.clockText).font(.system(size: 40, weight: .bold))
                    Spacer()
                    Label("Walking", systemImage: "figure.walk")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.brand)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(.softBrand, in: Capsule())
                }
                Text("\(metrics.outdoorTimeMS.clockText) outside · Arrive by \(arrival(afterMS: metrics.timeMS))")
                    .font(.footnote).foregroundStyle(.muted)
                if let why = whyText { Text(why).font(.footnote).foregroundStyle(.muted) }
            }
        }
    }

    private func arrival(afterMS timeMS: Int) -> String {
        Date.now.addingTimeInterval(Double(timeMS) / 1000).formatted(date: .omitted, time: .shortened)
    }

    /// The selected option's template explanation, led by the typed preference it applies, or else by "Why:".
    private var whyText: String? {
        guard let session = model.session,
              let explanation = model.options.first(where: { $0.route.path.pathID == session.selectedPathID })?.explanation
        else { return nil }
        let body = model.inputs.wheelchair && model.options.count == 1 && explanation.hasPrefix("Fastest route")
            ? "Fastest route that meets your accessibility setting" : explanation
        return "\(model.typedPreferenceLabel ?? "Why"): \(body)"
    }

    /// With no preference set, weather alternatives are scored with Balanced weights, so Balanced shows as chosen.
    private var shownPreset: Preset {
        model.inputs.preference?.preset ?? (model.options.count > 1 ? .balanced : .fastest)
    }

    private var presets: some View {
        HStack(spacing: 6) {
            ForEach(TripModel.presets, id: \.preset) { entry in
                let isSelected = shownPreset == entry.preset
                Button(entry.title) { model.setPreset(entry.preset) }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isSelected ? .white : .ink)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(isSelected ? .brand : .controlSurface, in: Capsule())
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var preferenceStatus: some View {
        if model.isInterpretingPreference {
            HStack(spacing: 8) {
                ProgressView()
                Text("Reading your preference").font(.footnote).foregroundStyle(.muted)
            }
        } else if let message = model.preferenceMessage {
            MessageBanner(text: message, color: .muted)
        }
    }

    private var optionList: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(Array(model.options.enumerated()), id: \.element.route.routeID) { index, option in
                    optionRow(option, title: title(of: option, at: index))
                }
            }
        }
        .frame(maxHeight: 190)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func title(of option: NavigationSession.RankedRoute, at index: Int) -> String {
        let metrics = option.route.path.metrics
        let fastest = model.options.map(\.route.path.metrics.timeMS).min()
        return switch true {
        case model.options.count > 1 && index == 0: "Recommended"
        case metrics.timeMS == fastest: "Fastest"
        case metrics.outdoorTimeMS == 0: "All indoors"
        default: "Alternative"
        }
    }

    private func optionRow(_ option: NavigationSession.RankedRoute, title: String) -> some View {
        let metrics = option.route.path.metrics
        let isSelected = model.session?.selectedPathID == option.route.path.pathID
        let isAccessible = model.isWheelchairAccessible(option.route)
        // A lone option's explanation is already the "Why:" line, which also carries the weather reason once for all options.
        let weatherPrefixes = DiscomfortFactor.allCases.map(\.prefix)
        let detail = model.options.count > 1
            ? option.explanation.map { text in weatherPrefixes.first(where: text.hasPrefix).map { String(text.dropFirst($0.count)) } ?? text }
            : (model.inputs.wheelchair && !model.hasUnverifiedEntrance ? "Wheelchair accessible" : nil)
        return Button { model.selectOption(option.route.path.pathID) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.bold))
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(.muted).multilineTextAlignment(.leading)
                    }
                    if !isAccessible {
                        Label("Not wheelchair accessible", systemImage: "exclamationmark.triangle")
                            .font(.caption.weight(.semibold)).foregroundStyle(.warning)
                    } else if model.hasUnverifiedEntrance {
                        Label("Accessible entrance not verified", systemImage: "exclamationmark.triangle")
                            .font(.caption.weight(.semibold)).foregroundStyle(.warning)
                    }
                }
                Spacer()
                Text(metrics.timeMS.clockText).font(.subheadline.weight(.bold))
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22)).foregroundStyle(isSelected ? .brand : .line)
            }
            .padding(12)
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

/// SH1. The switch applies at once; Apply Changes sends the typed text, which the route screen then reports on.
struct PreferencesSheet: View {
    let model: TripModel
    @Binding var wheelchair: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var preferenceText = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if model.canInterpretPreference { ownWords }
                toggleRow("Wheelchair accessible", detail: "Uses accessible entrances, ramps, and elevators. Never stairs.",
                          isOn: $wheelchair)
                Divider()
                Button("Apply Changes", action: apply)
                    .buttonStyle(PanelButtonStyle(height: CGFloat.routeButtonHeight))
                    .disabled(model.isInterpretingPreference)
            }
            .padding(CGFloat.screenMargin)
        }
        .scrollBounceBehavior(.basedOnSize)
        // Editing in place, because a separate "Edit wording" step confused people in usability testing.
        .onAppear { preferenceText = model.inputs.preference?.rawText ?? "" }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button("Close", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.ink)
                .frame(width: 36, height: 36)
                .background(.controlSurface, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("Route preferences").font(.system(size: 20, weight: .bold))
                Text("Tell A2B what matters this trip").font(.footnote).foregroundStyle(.muted)
            }
        }
    }

    private var ownWords: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow(text: "In your own words").foregroundStyle(.muted)
            TextField("e.g. Keep me indoors, it's cold", text: $preferenceText, axis: .vertical)
                .lineLimit(3...5)
                .submitLabel(.done)
                .padding(12)
                .background(.controlSurface, in: .rect(cornerRadius: CGFloat.buttonRadius))
                .overlay { RoundedRectangle(cornerRadius: CGFloat.buttonRadius).stroke(Color.line, lineWidth: 1) }
            Text("Try: Fastest route · Keep me indoors · Prefer walking outside · Keep me dry without a huge detour")
                .font(.caption).foregroundStyle(.muted)
        }
    }

    private func toggleRow(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.muted)
            }
        }
        .tint(.success)
    }

    /// Text already applied isn't sent again, so closing with Apply after only a switch change costs no request.
    private func apply() {
        let text = preferenceText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, text != model.inputs.preference?.rawText {
            Task { await model.interpretPreference(text) }
        }
        dismiss()
    }
}
