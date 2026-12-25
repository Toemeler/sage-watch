import SwiftUI
import WatchKit

/// The face, and Apple's way of editing it: hold, "Bearbeiten", swipe between the pages, turn the crown.
struct FaceScreen: View {
    enum Stage { case face, library, editing }

    @StateObject private var driver = FlowDriver()
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.scenePhase) private var phase

    @State private var stage: Stage = .face
    /// 0 = full screen, 1 = library, a little more while the finger is still down
    @State private var shrink: CGFloat = 0
    /// 0 = library, 1 = editing
    @State private var edit: CGFloat = 0
    @State private var page: EditPage = .style
    @State private var pull: CGFloat = 0
    @State private var crown: Double = 0
    @State private var over: Double = 0
    @State private var breathing = false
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
    }

    // MARK: layers

    private var canvas: some View {
        ZStack {
            Color.black
            TimelineView(.everyMinute) { context in
                face
                    .onChange(of: context.date) { _, date in
                        if dimmed { driver.still(at: date) }
                    }
            }
            if stage != .face {
                LibraryOverlay(open: openEditor)
                    .opacity(Double(min(1, max(0, shrink)) * (1 - edit)))
            }
            if stage == .editing {
                EditOverlay(page: page, pull: pull, look: driver.look, crown: crown)
                    .opacity(Double(edit))
                CrownReader(last: page.count - 1, position: $crown, turned: turned, rested: rested)
                    .id(page)
            }
        }
        .frame(width: 162, height: 197)
        .contentShape(Rectangle())
        .onTapGesture {
            if stage == .library { backToFace() }
        }
        .gesture(hold)
        .simultaneousGesture(swipe)
        .onChange(of: holding) { _, now in now ? held() : released() }
    }

    private var face: some View {
        // library: 100 pt wide, 7 pt higher. editing: 124.94 pt wide, in the middle
        let library = 1 + (0.61728 - 1) * shrink
        let size = library + (0.77124 - library) * edit
        let lift = -7 * shrink * (1 - edit)
        return Group {
            if let image = driver.image {
                Image(decorative: image, scale: 2)
            } else {
                Color.black
            }
        }
        .frame(width: 162, height: 197)
        .clipShape(RoundedRectangle(cornerRadius: stage == .face ? 0 : 28, style: .continuous))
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
        if dimmed {
            driver.still(at: Date())
        } else if phase == .background {
            driver.pause()
        } else {
            driver.run()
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
        WKInterfaceDevice.current().play(.click)
        switch stage {
        case .face:
            stage = .library
            driver.prepareStyles()
            withAnimation(.easeOut(duration: 0.25)) { shrink = 1.14 }
        case .library:
            break
        case .editing:
            closeEditor()
        }
    }

    private func released() {
        guard stage == .library, shrink > 1 else { return }
        withAnimation(.easeOut(duration: 0.125)) { shrink = 1 }
    }

    // MARK: ways in and out

    private func backToFace() {
        withAnimation(.easeInOut(duration: 0.3)) { shrink = 0 } completion: {
            if shrink == 0 { stage = .face }
        }
    }

    private func openEditor() {
        page = .style
        crown = page.position(in: driver.look)
        over = 0
        stage = .editing
        withAnimation(.easeInOut(duration: 0.3)) { edit = 1 } completion: {
            if stage == .editing { breathing = true }
        }
    }

    private func closeEditor() {
        settle()
        driver.save()
        breathing = false
        withAnimation(.easeInOut(duration: 0.3)) { edit = 0 } completion: {
            if edit == 0, stage == .editing { stage = .library }
        }
    }

    /// the wrist went down: always-on shows the plain face
    private func closeAtOnce() {
        if stage == .editing {
            settle()
            driver.save()
        }
        breathing = false
        stage = .face
        shrink = 0
        edit = 0
        over = 0
    }

    // MARK: pages

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard stage == .editing else { return }
                let x = value.translation.width
                // the first and last page give way, but come back
                let stuck = (page == .style && x > 0) || (page == .color && x < 0)
                pull = stuck ? x * 0.4 : x
            }
            .onEnded { value in
                guard stage == .editing else { return }
                let x = value.predictedEndTranslation.width
                var target = page.rawValue
                if x < -60 { target += 1 }
                if x > 60 { target -= 1 }
                go(to: EditPage(rawValue: min(2, max(0, target))) ?? page)
            }
    }

    private func go(to next: EditPage) {
        guard next != page else {
            withAnimation(.easeOut(duration: 0.25)) { pull = 0 }
            return
        }
        settle()
        let step: CGFloat = next.rawValue > page.rawValue ? 1 : -1
        // same picture, new page: only the rest of the way is animated
        page = next
        pull += step * EditOverlay.pageWidth
        crown = next.position(in: driver.look)
        withAnimation(.easeOut(duration: 0.25)) { pull = 0 }
        breathing = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if stage == .editing { breathing = true }
        }
    }

    // MARK: crown

    private func turned(_ offset: Double) {
        guard stage == .editing else { return }
        breathing = false
        let last = Double(page.count - 1)
        over = min(1, max(0, max(-offset, offset - last)))
        page.apply(min(last, max(0, offset)), to: &driver.look)
    }

    private func rested() {
        guard stage == .editing else { return }
        settle()
        withAnimation(.easeOut(duration: 0.25)) { over = 0 }
        crown = page.position(in: driver.look)
    }

    /// always ends on one option
    private func settle() {
        page.apply(page.position(in: driver.look).rounded(), to: &driver.look)
    }
}
