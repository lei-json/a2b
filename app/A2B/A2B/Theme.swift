import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension ShapeStyle where Self == Color {
    static var brand: Color { Color(hex: 0x0877EF) }
    static var softBrand: Color { Color(hex: 0xEAF4FF) }
    static var bannerGreen: Color { Color(hex: 0x15995E) }
    static var success: Color { Color(hex: 0x16A066) }
    static var ink: Color { Color(hex: 0x18212F) }
    static var muted: Color { Color(hex: 0x667085) }
    static var line: Color { Color(hex: 0xE5E8EC) }
    static var controlSurface: Color { Color(hex: 0xF3F5F7) }
    static var warning: Color { Color(hex: 0x8A5A00) }
    static var danger: Color { Color(hex: 0xC9342F) }
    static var softDanger: Color { Color(hex: 0xFDECEC) }
    static var mapBackground: Color { Color(hex: 0xEDF0EB) }
    static var mapPath: Color { Color(hex: 0xFFFFFF) }
    static var mapPathEdge: Color { Color(hex: 0xD5DBD7) }
    /// Not on the board: a step darker than the map background, so buildings read as places without competing with the route.
    static var mapBuilding: Color { Color(hex: 0xDCE1DA) }
    static var mapBuildingEdge: Color { Color(hex: 0xC4CBC2) }
}

extension CGFloat {
    static let screenMargin: CGFloat = 18
    static let panelRadius: CGFloat = 26
    static let buttonRadius: CGFloat = 14
    static let optionRadius: CGFloat = 12
    static let routeButtonHeight: CGFloat = 51
    static let navigateButtonHeight: CGFloat = 47
}

struct PanelButtonStyle: ButtonStyle {
    var height = CGFloat.navigateButtonHeight
    var isPrimary = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: height)
            .foregroundStyle(isPrimary ? Color.white : .brand)
            .background(isPrimary ? Color.brand : .controlSurface, in: .rect(cornerRadius: CGFloat.buttonRadius))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

/// A custom panel rather than a native `.sheet`, because the attribution and camera need to know its height and an
/// overlay can't sit on top of a sheet.
struct BottomPanel<Content: View>: View {
    @Binding var height: CGFloat
    var showsGrabber = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsGrabber {
                Capsule().fill(Color.line).frame(width: 36, height: 5).frame(maxWidth: .infinity).padding(.top, -8)
            }
            content
        }
            .padding(CGFloat.screenMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .background {
                UnevenRoundedRectangle(topLeadingRadius: CGFloat.panelRadius, topTrailingRadius: CGFloat.panelRadius)
                    .fill(.white)
                    .shadow(color: .black.opacity(0.12), radius: 12, y: -2)
                    .ignoresSafeArea(edges: .bottom)
            }
    }
}

struct MessageBanner: View {
    let text: String
    var color = Color.warning
    var actionTitle: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            Text(text).font(.footnote.weight(.medium)).foregroundStyle(color)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle {
                Button(actionTitle, action: action).font(.footnote.weight(.semibold)).foregroundStyle(.brand)
            }
        }
        .padding(10)
        .background(.controlSurface, in: .rect(cornerRadius: CGFloat.optionRadius))
    }
}

/// The small capitals over a banner or a field on the board, such as "NOW" or "START".
struct Eyebrow: View {
    let text: String

    var body: some View {
        Text(text.uppercased()).font(.system(size: 11, weight: .bold)).tracking(0.8)
    }
}
