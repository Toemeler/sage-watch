import SwiftUI
import WatchKit

/// The face, and Apple's way of changing its colour: hold, "Bearbeiten", turn the crown. A double tap opens the light mode.
struct FaceScreen: View {
    enum Stage { case face, library, editing, light }

    @StateObject private var driver = FlowDriver()
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.scenePhase) private var phase

    @State private var stage: Stage = .face
    /// 0 = full screen, 1 = library, a little more while the finger is still down
    @State private var shrink: CGFloat = 0
    /// 0 = library, 1 = editing
    @State private var edit: CGFloat = 0
    /// how far the crown is past the first or last colour (0...1)
    @State private var over: Double = 0
    @State private var breathing = false
    /// the editor is built while the library stands still, so that opening it does not hold up the picture
    @State private var prepared = false
    @GestureState private var holding = false

    var body: some View {
        GeometryReader { geo in
            let fit = min(geo.size.width / 162, geo.size.height / 197)
            canvas
                .frame(width: 162, height: 197)
                .scaleEffect(fit)
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
        ._statusBarHidden(true)
        .onAppear { update() }
        .onChange(of: phase) { _, _ in update() }
        .onChange(of: dimmed) { _, now in
            if now { closeAtOnce() }
            update()
        }
        // by itself after a while, or with a tap on the time
        .onChange(of: driver.light.active) { _, now in
            if !now, stage == .light { stage = .face }
        }
    }

    // MARK: layers

    private var canvas: some View {
        ZStack {
            Color.black
            TimelineView(.everyMinute) { context in
                face
                    .onChange(of: context.date) { _, date in
                        if dimmed { driver.still(at: date) }
                        FlowLogger.shared.minute(dimmed: dimmed)
                    }
            }
            if stage == .library || stage == .editing {
                LibraryOverlay(size: librarySize, lift: -7 * shrink * (1 - edit), open: openEditor)
                    .opacity(Double(min(1, max(0, shrink)) * (1 - edit)))
            }
            if stage == .editing || (stage == .library && prepared) {
                EditOverlay(position: driver.look.colorPosition, over: over)
                    .opacity(Double(edit))
                    .accessibilityHidden(stage != .editing)
            }
            if stage == .editing {
                CrownScroller(count: FlowColor.all.count, start: driver.look.colorPosition, turned: turned, rested: rested)
                // only the crown moves the colours, not a finger
                Color.clear.contentShape(Rectangle())
            }
            if stage == .light { LightOverlay(mode: driver.light) }
        }
        .frame(width: 162, height: 197)
        .contentShape(Rectangle())
        .gesture(TapGesture(count: stage == .face ? 2 : 1).onEnded {
            if stage == .face { openLight() } else if stage == .library { backToFace() }
        })
        .simultaneousGesture(hold)
        .onChange(of: holding) { _, now in now ? held() : released() }
    }

    /// library: 100 pt wide, 7 pt higher. editing: 124.94 pt wide, in the middle
    private var librarySize: CGFloat {
        let library = 1 + (0.61728 - 1) * shrink
        return library + (0.77124 - library) * edit
    }

    private var face: some View {
        let size = librarySize
        let lift = -7 * shrink * (1 - edit)
        return FlowPicture(screen: driver.screen)
        .frame(width: 162, height: 197)
        .overlay {
            // it goes while the face shrinks
            FocusBadge(dimmed: dimmed, hidden: stage == .light, spoken: stage == .face)
                .opacity(Double(1 - min(1, max(0, shrink))))
        }
        .clipShape(RoundedRectangle(cornerRadius: stage == .face || stage == .light ? 0 : 37 - 9 / size, style: .continuous))
        .scaleEffect(breathing ? 0.94 : 1)
        .animation(breathing ? .timingCurve(0.3333, 0, 0.6667, 1, duration: 0.6).repeatForever(autoreverses: true)
                             : .easeOut(duration: 0.2), value: breathing)
        .scaleEffect(size * (1 - 0.15 * over))
        .opacity(1 - 0.5 * over)
        .offset(y: lift)
    }

    // MARK: awake, always-on, hidden

    private func update() {
        if phase == .active || phase == .inactive { FlowSession.shared.start() }
        FlowLogger.shared.seen(dimmed: dimmed, hidden: phase == .background)
        if dimmed {
            driver.still(at: Date())
        } else if phase == .background {
            driver.light.close()
            driver.pause()
        } else {
            driver.run()
            if phase == .active { FocusNow.shared.look() }
        }
    }

    // MARK: hold

    private var hold: some Gesture {
        LongPressGesture(minimumDuration: 0.5, maximumDistance: stage == .editing ? 10 : 162)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($holding) { value, state, _ in
                if case .second(true, _) = value { state = true }
            }
    }

    private func held() {
        guard stage != .light else { return }
        WKInterfaceDevice.current().play(.click)
        switch stage {
        case .face:
            stage = .library
            withAnimation(.easeOut(duration: 0.25)) { shrink = 1.14 } completion: { prepared = stage != .face }
        case .library:
            break
        case .editing:
            closeEditor()
        case .light:
            break
        }
    }

    private func released() {
        guard stage == .library, shrink > 1 else { return }
        withAnimation(.easeOut(duration: 0.125)) { shrink = 1 }
    }

    // MARK: ways in and out

    private func openLight() {
        stage = .light
        driver.openLight()
    }

    private func backToFace() {
        withAnimation(.easeInOut(duration: 0.3)) { shrink = 0 } completion: {
            if shrink == 0 {
                stage = .face
                prepared = false
            }
        }
    }

    private func openEditor() {
        over = 0
        stage = .editing
        driver.set(editing: true)
        withAnimation(.easeInOut(duration: 0.3)) { edit = 1 } completion: {
            if stage == .editing { breathing = true }
        }
    }

    private func closeEditor() {
        driver.settle()
        driver.save()
        breathing = false
        withAnimation(.easeInOut(duration: 0.3)) { edit = 0 } completion: {
            if edit == 0, stage == .editing {
                stage = .library
                driver.set(editing: false)
            }
        }
    }

    /// the wrist went down: always-on shows the plain face
    private func closeAtOnce() {
        if stage == .editing {
            driver.settle()
            driver.save()
        }
        // while the watch goes to always-on the digits grow again
        driver.light.close()
        breathing = false
        prepared = false
        stage = .face
        driver.set(editing: false)
        shrink = 0
        edit = 0
        over = 0
    }

    // MARK: crown

    private func turned(_ offset: Double) {
        guard stage == .editing else { return }
        breathing = false
        let last = Double(FlowColor.all.count - 1)
        over = min(1, max(0, max(-offset, offset - last)))
        driver.turn(to: min(last, max(0, offset)))
    }

    private func rested() {
        guard stage == .editing else { return }
        driver.rest()
        withAnimation(.easeOut(duration: 0.25)) { over = 0 }
        if edit == 1 { breathing = true }
    }
}
