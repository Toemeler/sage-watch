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

/// Title, button, and the grey outline around the small face.
struct LibraryOverlay: View {
    /// size of the small face (1 = full screen) and how far it is moved up
    let size: CGFloat
    let lift: CGFloat
    let open: () -> Void

    var body: some View {
        ZStack {
            // 3 pt wide, 6 pt away from the face
            RoundedRectangle(cornerRadius: 37 * size, style: .continuous)
                .strokeBorder(Color(white: 0.25), lineWidth: 3)
                .frame(width: 162 * size + 18, height: 197 * size + 18)
                .position(x: 81, y: 98.5 + lift)
                .allowsHitTesting(false)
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

    /// how far the pages are moved: 0 = first page, 1 = second
    let place: CGFloat
    let look: FlowLook
    /// how far the crown is past the first or last option (0...1)
    let over: Double

    var body: some View {
        ZStack {
            tabs
            ForEach(EditPage.allCases, id: \.self) { p in
                keyline(p)
                    .scaleEffect(1 - 0.15 * over)
                    .opacity(1 - 0.5 * over)
                    .offset(x: (CGFloat(p.rawValue) - place) * Self.pageWidth)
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
        let name = p.name(of: Int(p.position(in: look).rounded()))
        let tag = EditSizes.tag(name)
        return ZStack {
            RoundedRectangle(cornerRadius: 25.48, style: .continuous)
                .strokeBorder(Color.green, lineWidth: 1.5)
                .frame(width: 141.44, height: 168.44)
                .position(x: 81, y: 98.5)
            Text(EditSizes.dividable(name))
                .accessibilityLabel(name)
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(.black)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: EditSizes.nameWidth)
                .frame(width: tag.width, height: tag.height)
                .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.green))
                .position(x: 81, y: EditSizes.tagTop(name) + tag.height / 2)
        }
        .frame(width: 162, height: 197)
    }
}

/// Round swatches at the right edge. The ring stays, the crown moves the column. Towards both ends the dots get
/// smaller along a curve and move together, so that the gaps stay 9 pt.
private struct ColorColumn: View {
    let position: Double

    private struct Dot: Identifiable {
        var id: Int
        var y: Double
        var size: Double
    }

    private var dots: [Dot] {
        var all = FlowColor.all.indices.map { i -> Dot in
            let y = (Double(i) - position) * 19
            return Dot(id: i, y: y, size: EditSizes.dot(y))
        }
        var moved = 0.0
        for i in all.indices.reversed() where all[i].y < 0 {
            let less = 10 * (1 - all[i].size)
            all[i].y += moved + less / 2
            moved += less
        }
        moved = 0
        for i in all.indices where all[i].y > 0 {
            let less = 10 * (1 - all[i].size)
            all[i].y -= moved + less / 2
            moved += less
        }
        return all.filter { $0.size > 0.01 }
    }

    var body: some View {
        ZStack {
            ForEach(dots) { dot in
                Circle()
                    .fill(LinearGradient(stops: Self.stops(FlowColor.all[dot.id]), startPoint: .top, endPoint: .bottom))
                    .frame(width: 10, height: 10)
                    .scaleEffect(dot.size)
                    .offset(y: dot.y)
            }
            Circle()
                .strokeBorder(.white, lineWidth: 1.5)
                .frame(width: 17, height: 17)
        }
        .frame(width: 17, height: 197)
        .position(x: 152.5, y: (EditSizes.column.top + EditSizes.column.bottom) / 2)
    }

    private static func stops(_ c: FlowColor) -> [Gradient.Stop] {
        c.swatch.map { stop in
            let q = FlowRamp.rgb(stop.1)
            return Gradient.Stop(color: Color(.sRGB, red: Double(q.x), green: Double(q.y), blue: Double(q.z)), location: CGFloat(stop.0))
        }
    }
}

/// The swipe between the pages: the system's own page view, invisible. It says where the pages are and which one is chosen.
/// Not a second scroll view: watchOS would give it the crown, and the crown must move the options.
struct PageSwiper: View {
    /// where the pages are while they move: 0 = first page, 1 = second
    let moved: (CGFloat) -> Void
    /// the system has decided on another page
    let chosen: (EditPage) -> Void
    /// the pages stand still
    let rested: () -> Void

    @State private var page = EditPage.style
    @State private var last: CGFloat = 0
    @State private var steps = 0
    @State private var onTheWay = false

    private struct Stop: Hashable {
        var page: EditPage
        var steps: Int
    }

    var body: some View {
        TabView(selection: $page) {
            ForEach(EditPage.allCases, id: \.self) { p in
                Color.clear
                    .contentShape(Rectangle())
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("pages")).minX } action: { x in
                        // a page far outside may be parked anywhere
                        guard abs(x) <= EditOverlay.pageWidth + 1 else { return }
                        last = CGFloat(p.rawValue) - x / EditOverlay.pageWidth
                        steps += 1
                        if abs(last - last.rounded()) > 0.01 { onTheWay = true }
                        moved(last)
                    }
                    .tag(p)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .coordinateSpace(.named("pages"))
        .frame(width: EditOverlay.pageWidth, height: 197)
        .onChange(of: page) { _, now in chosen(now) }
        .task(id: Stop(page: page, steps: steps)) {
            // no movement for a moment, and not held by a finger between two pages
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, onTheWay, abs(last - CGFloat(page.rawValue)) < 0.03 else { return }
            onTheWay = false
            moved(CGFloat(page.rawValue))
            rested()
        }
    }
}

/// The crown: the system's own paging with 150 pt per option, invisible. Only its position is used.
struct CrownScroller: View {
    static let step: CGFloat = 150

    let count: Int
    let start: Double
    let turned: (Double) -> Void
    let rested: () -> Void

    @State private var position = ScrollPosition(edge: .top)
    /// false until the list stands at the current option
    @State private var ready = false
    @State private var option = 0

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { _ in Color.clear.frame(width: 162, height: Self.step) }
            }
        }
        .scrollPosition($position)
        .scrollTargetBehavior(.paging)
        .onScrollGeometryChange(for: Double.self) { Double($0.contentOffset.y / Self.step) } action: { _, now in
            guard ready else {
                if abs(now - start) < 0.02 { ready = true }
                return
            }
            turned(now)
            option = min(count - 1, max(0, Int(now.rounded())))
        }
        .onScrollPhaseChange { _, phase in if ready, phase == .idle { rested() } }
        .sensoryFeedback(.selection, trigger: option) { _, _ in ready }
        .frame(width: 162, height: Self.step)
        .onAppear {
            option = Int(start.rounded())
            position.scrollTo(y: CGFloat(start) * Self.step)
            if start < 0.02 { ready = true }
        }
    }
}
