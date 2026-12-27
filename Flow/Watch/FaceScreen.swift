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
    /// the page whose options the crown moves, and how far the pages are moved (0 = first page, 1 = second)
    @State private var page: EditPage = .style
    @State private var place: CGFloat = 0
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
                        FlowLogger.shared.minute(dimmed: dimmed)
                    }
            }
            if stage != .face {
                LibraryOverlay(size: librarySize, lift: -7 * shrink * (1 - edit), open: openEditor)
                    .opacity(Double(min(1, max(0, shrink)) * (1 - edit)))
            }
            if stage == .editing {
                EditOverlay(place: place, look: driver.look, over: over)
                    .opacity(Double(edit))
                CrownScroller(count: page.count, start: page.position(in: driver.look), turned: turned, rested: rested)
                    .id(page)
                PageSwiper(moved: swiped, chosen: chosen, rested: landed)
            }
        }
        .frame(width: 162, height: 197)
        .contentShape(Rectangle())
        .onTapGesture {
            if stage == .library { backToFace() }
        }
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
        .clipShape(RoundedRectangle(cornerRadius: stage == .face ? 0 : 37 - 9 / size, style: .continuous))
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
        place = 0
        over = 0
        stage = .editing
        driver.set(editing: true)
        withAnimation(.easeInOut(duration: 0.3)) { edit = 1 } completion: {
            if stage == .editing { breathing = true }
        }
    }

    private func closeEditor() {
        settle()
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
            settle()
            driver.save()
        }
        breathing = false
        stage = .face
        driver.set(editing: false)
        shrink = 0
        edit = 0
        over = 0
    }

    // MARK: pages

    private func swiped(_ now: CGFloat) {
        guard stage == .editing else { return }
        place = now
        if abs(now - now.rounded()) > 0.01 { breathing = false }
    }

    /// from now on the crown moves the options of this page
    private func chosen(_ next: EditPage) {
        guard stage == .editing, next != page else { return }
        settle()
        over = 0
        page = next
    }

    private func landed() {
        guard stage == .editing else { return }
        if edit == 1 { breathing = true }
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
        if edit == 1 { breathing = true }
    }

    /// always ends on one option
    private func settle() {
        page.apply(page.position(in: driver.look).rounded(), to: &driver.look)
    }
}
