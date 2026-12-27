import SwiftUI
import UIKit

/// The colour is the only thing that can be changed. The digits always have style I, the background is always on.
extension FlowLook {
    /// where the crown stands in the list of colours; between two of them while it turns
    var colorPosition: Double {
        get { Double(color) + (color == nextColor ? 0 : Double(colorBlend)) }
        set {
            let last = FlowColor.all.count - 1
            let from = min(last, max(0, Int(newValue.rounded(.down))))
            let blend = Float(newValue - Double(from))
            color = from
            nextColor = blend > 0 ? min(last, from + 1) : from
            colorBlend = nextColor == from ? 0 : blend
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

/// Title, green frame, name of the colour, and the column of colours.
struct EditOverlay: View {
    static let title = "FARBE"

    let position: Double
    /// how far the crown is past the first or last colour (0...1)
    let over: Double

    var body: some View {
        ZStack {
            Text(Self.title)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
                .position(x: 81, y: 7)
            keyline
                .scaleEffect(1 - 0.15 * over)
                .opacity(1 - 0.5 * over)
            ColorColumn(position: position)
        }
        .frame(width: 162, height: 197)
        .allowsHitTesting(false)
    }

    private var keyline: some View {
        let last = FlowColor.all.count - 1
        let name = FlowColor.all[min(last, max(0, Int(position.rounded())))].name.uppercased()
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

/// The crown: the system's own paging with 150 pt per option, invisible, one stop per colour. Only its position is used.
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
                // The list can already stand there when it appears. Then the first thing it says is that the crown turns.
                if abs(now - start) < 0.25 { ready = true }
                #if targetEnvironment(simulator)
                FlowSmooth.shared.unheard(now, start)
                #endif
                return
            }
            turned(now)
            option = min(count - 1, max(0, Int(now.rounded())))
        }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting || phase == .decelerating { ready = true }
            if ready, phase == .idle { rested() }
        }
        .sensoryFeedback(.selection, trigger: option) { _, _ in ready }
        .frame(width: 162, height: Self.step)
        .onAppear {
            option = Int(start.rounded())
            position.scrollTo(y: CGFloat(start) * Self.step)
            if start < 0.02 { ready = true }
        }
    }
}
