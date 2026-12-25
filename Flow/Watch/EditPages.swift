import SwiftUI
import UIKit

/// The three pages of the editor, in Apple's order.
enum EditPage: Int, CaseIterable, Hashable {
    case style, background, color

    var title: String {
        switch self {
        case .style: return "SCHRIFTART"
        case .background: return "HINTERGRUND"
        case .color: return "FARBE"
        }
    }

    var count: Int { self == .color ? FlowColor.all.count : 2 }

    func name(of option: Int) -> String {
        switch self {
        case .style: return FlowStyle(rawValue: option)?.name ?? ""
        case .background: return option == 0 ? "EIN" : "AUS"
        case .color: return FlowColor.all[min(max(0, option), FlowColor.all.count - 1)].name.uppercased()
        }
    }

    /// where the crown stands for this look; between two options while it turns
    func position(in look: FlowLook) -> Double {
        switch self {
        case .style: return Double(look.style.rawValue) + (look.style == look.nextStyle ? 0 : Double(look.styleBlend))
        case .background: return Double(look.cover)
        case .color: return Double(look.color) + (look.color == look.nextColor ? 0 : Double(look.colorBlend))
        }
    }

    func apply(_ position: Double, to look: inout FlowLook) {
        let last = count - 1
        let from = min(last, max(0, Int(position.rounded(.down))))
        let to = min(last, from + 1)
        let blend = Float(position - Double(from))
        switch self {
        case .style:
            look.style = FlowStyle(rawValue: from) ?? .one
            look.nextStyle = blend > 0 ? (FlowStyle(rawValue: to) ?? .one) : look.style
            look.styleBlend = look.nextStyle == look.style ? 0 : blend
        case .background:
            look.cover = Float(min(1, max(0, position)))
        case .color:
            look.color = from
            look.nextColor = blend > 0 ? to : from
            look.colorBlend = look.nextColor == look.color ? 0 : blend
        }
    }
}

/// Title and button over the small face.
struct LibraryOverlay: View {
    let open: () -> Void

    var body: some View {
        ZStack {
            Text("Flow")
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: 124)
                .position(x: 81, y: 11.5)
            Button(action: open) {
                Text("Bearbeiten")
                    .font(.system(size: 16))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 78, maxWidth: 110)
                    .frame(height: 31)
                    .modifier(GlassCapsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .position(x: 81, y: 179.5)
        }
        .frame(width: 162, height: 197)
    }
}

private struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(watchOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content.background(Capsule().fill(.white.opacity(0.18)))
        }
    }
}

/// Page titles, green frame, name of the option, and the colour column.
struct EditOverlay: View {
    static let pageWidth: CGFloat = 172

    let page: EditPage
    let pull: CGFloat
    let look: FlowLook
    let crown: Double

    /// how far the pages are moved: 0 = first page, 1 = second
    private var place: CGFloat { CGFloat(page.rawValue) - pull / Self.pageWidth }

    var body: some View {
        ZStack {
            tabs
            ForEach(EditPage.allCases, id: \.self) { p in
                keyline(p).offset(x: (CGFloat(p.rawValue) - place) * Self.pageWidth)
            }
            ColorColumn(position: EditPage.color.position(in: look))
                .offset(x: (2 - place) * Self.pageWidth)
        }
        .frame(width: 162, height: 197)
        .allowsHitTesting(false)
    }

    /// middle of each title when they stand in a row, 14 pt apart
    private static let titleCentres: [CGFloat] = {
        let font = UIFont.systemFont(ofSize: 14)
        var x: CGFloat = 0
        return EditPage.allCases.map { p in
            let width = NSAttributedString(string: p.title, attributes: [.font: font]).size().width
            defer { x += width + 14 }
            return x + width / 2
        }
    }()

    /// the point of that row which stands in the middle of the screen
    private var titlePlace: CGFloat {
        let c = Self.titleCentres
        let i = min(c.count - 2, max(0, Int(place.rounded(.down))))
        return c[i] + (c[i + 1] - c[i]) * (place - CGFloat(i))
    }

    /// the titles move with the swipe
    private var tabs: some View {
        ZStack {
            ForEach(EditPage.allCases, id: \.self) { p in
                let away = CGFloat(p.rawValue) - place
                Text(p.title)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(Double(max(0.2, 1 - 0.8 * min(1, abs(away))))))
                    .lineLimit(1)
                    .fixedSize()
                    .offset(x: Self.titleCentres[p.rawValue] - titlePlace)
            }
        }
        .position(x: 81, y: 7)
    }

    private func keyline(_ p: EditPage) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28.3, style: .continuous)
                .strokeBorder(Color.green, lineWidth: 1.5)
                .frame(width: 141.44, height: 168.44)
                .position(x: 81, y: 98.5)
            Text(p.name(of: Int(p.position(in: look).rounded())))
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.black)
                .lineLimit(1)
                .padding(.horizontal, 5)
                .frame(minWidth: 18)
                .frame(height: 15)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.green))
                .fixedSize()
                .position(x: 81, y: 182.2)
        }
        .frame(width: 162, height: 197)
    }
}

/// Round swatches at the right edge. The ring stays, the crown moves the column.
private struct ColorColumn: View {
    let position: Double

    var body: some View {
        ZStack {
            ForEach(Array(FlowColor.all.enumerated()), id: \.element.id) { i, color in
                let y = (Double(i) - position) * 19
                if abs(y) < 90 {
                    Circle()
                        .fill(LinearGradient(stops: Self.stops(color), startPoint: .top, endPoint: .bottom))
                        .frame(width: 10, height: 10)
                        .offset(y: y)
                        .opacity(abs(y) > 72 ? 0.35 : 1)
                }
            }
            Circle()
                .strokeBorder(.white, lineWidth: 1.5)
                .frame(width: 17, height: 17)
        }
        .frame(width: 17, height: 170)
        .position(x: 152.5, y: 98.5)
    }

    private static func stops(_ c: FlowColor) -> [Gradient.Stop] {
        c.swatch.map { stop in
            let q = FlowRamp.rgb(stop.1)
            return Gradient.Stop(color: Color(.sRGB, red: Double(q.x), green: Double(q.y), blue: Double(q.z)), location: CGFloat(stop.0))
        }
    }
}

/// Reads the crown: one firm click per option, and the way between two options.
struct CrownReader: View {
    let last: Int
    @Binding var position: Double
    let turned: (Double) -> Void
    let rested: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            // one step more on both ends, so that the first and last option can give way
            .digitalCrownRotation(detent: $position, from: -1, through: Double(last + 1), by: 1, sensitivity: .low,
                                  isContinuous: false, isHapticFeedbackEnabled: true,
                                  onChange: { event in turned(event.offset) }, onIdle: { rested() })
            .digitalCrownAccessory(.hidden)
            .onAppear { focused = true }
    }
}
