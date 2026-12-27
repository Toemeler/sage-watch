import SwiftUI

/// The light mode's finger, crown and red sign. Everything else of it is drawn into the picture of the face (FlowCore.c).
struct LightOverlay: View {
    let mode: LightMode

    @State private var crown = 0.0
    @State private var turned = 0.0
    @State private var pressing = false
    @GestureState private var down = false
    @FocusState private var focused: Bool

    private typealias L = LightDesign

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .gesture(touch)
            sign
            spoken
        }
        .frame(width: 162, height: 197)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        // no clicks: the lamp makes no sound and no vibration
        .digitalCrownRotation(detent: $crown, from: -10_000, through: 10_000, by: 1, sensitivity: .high, isContinuous: false,
                              isHapticFeedbackEnabled: false, onChange: { event in
            let steps = event.offset - turned
            turned = event.offset
            mode.turn(turns: steps / L.crownSteps)
        }, onIdle: {
            #if targetEnvironment(simulator)
            FlowSmooth.shared.crown(turned, mode.level)
            #endif
        })
        .digitalCrownAccessory(.hidden)
        .onAppear { focused = true }
        // it may have come too early for the crown
        .task {
            try? await Task.sleep(nanoseconds: 100_000_000)
            focused = true
        }
        // taken away without coming up
        .onChange(of: down) { _, now in
            if !now, pressing {
                pressing = false
                mode.cancel()
            }
        }
    }

    private var touch: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($down) { _, state, _ in state = true }
            .onChanged { g in
                guard !pressing else { return }
                pressing = true
                mode.down(g.startLocation.x, g.startLocation.y)
            }
            .onEnded { g in
                pressing = false
                mode.up(g.location.x, g.location.y)
            }
    }

    private var knob: CGFloat {
        guard mode.known else { return CGFloat(L.switch[0]) }
        return CGFloat(mode.on ? L.switch[0] + LightPlaces.way : L.switch[0] - LightPlaces.way)
    }

    /// it did not work: for a moment on the knob
    private var sign: some View {
        Circle()
            .fill(.white)
            .frame(width: 34, height: 34)
            .overlay(Text(verbatim: "!").font(.system(size: 24, weight: .bold)).foregroundStyle(Color(red: 0.878, green: 0.125, blue: 0.106)))
            .position(x: knob, y: CGFloat(L.switch[1]))
            .opacity(mode.warning ? 1 : 0)
            .animation(.spring(response: L.colourMove, dampingFraction: 1), value: mode.warning)
            .animation(.spring(response: L.knobMove, dampingFraction: 1), value: mode.on)
            .allowsHitTesting(false)
            .accessibilityHidden(!mode.warning)
    }

    /// the same things for VoiceOver
    private var spoken: some View {
        let row = LightPlaces.dots(mode.control.presets.count)
        return ZStack {
            place("Licht", L.switch[0], L.switch[1], L.switch[2], L.switch[3]) { mode.toggle() }
                .accessibilityValue(says)
                .accessibilityAdjustableAction { mode.adjust($0 == .increment ? 0.1 : -0.1) }
            ForEach(Array(mode.control.presets.enumerated()), id: \.element.id) { i, p in
                place(p.name, row.x[i], L.dotsY, row.size, row.size) { mode.choose(i) }
                    .accessibilityAddTraits(mode.known && mode.control.state.tint == p.tint ? .isSelected : [])
            }
            place("Uhrzeit", 162 - L.timeTap[0] / 2, L.timeTap[1] / 2, 50, 40) { mode.close() }
        }
        .allowsHitTesting(false)
    }

    private var says: String {
        guard mode.known else { return "unbekannt" }
        return mode.on ? "an, \(Int((mode.level * 100).rounded())) %" : "aus"
    }

    private func place(_ name: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ action: @escaping () -> Void) -> some View {
        Color.clear
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
            .position(x: x, y: y)
    }
}
