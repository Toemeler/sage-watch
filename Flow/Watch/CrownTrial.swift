import SwiftUI

/// Only for one test run: ways to make sure that the crown moves the options and never the pages.
enum CrownTrial {
    static let way = UserDefaults.standard.integer(forKey: "flow.try")
}

struct TrialScrollers: View {
    let page: EditPage
    let start: Double
    let turned: (Double) -> Void
    let rested: () -> Void
    let moved: (CGFloat) -> Void
    let landed: () -> Void

    @FocusState private var crown: Bool

    private var options: some View {
        CrownScroller(count: page.count, start: start, turned: turned, rested: rested)
    }

    var body: some View {
        ZStack {
            switch CrownTrial.way {
            case 1:
                options.focusable().focused($crown).onAppear { crown = true }.id(page)
                PageScroller(moved: moved, rested: { landed(); crown = true })
            case 2:
                options.focused($crown).onAppear { crown = true }.id(page)
                PageScroller(moved: moved, rested: { landed(); crown = true })
            case 3:
                options.id(page)
                PageScroller(moved: moved, rested: landed).focusable(false)
            case 4:
                options.id(page)
                TrialTabs(moved: moved, rested: landed)
            case 5:
                options.id(page)
                TrialDrag(moved: moved, rested: landed)
            default:
                PageScroller(moved: moved, rested: landed)
                options.id(page).allowsHitTesting(false)
            }
        }
    }
}

private struct TrialTabs: View {
    let moved: (CGFloat) -> Void
    let rested: () -> Void
    @State private var page = EditPage.style

    var body: some View {
        TabView(selection: $page) {
            ForEach(EditPage.allCases, id: \.self) { p in
                Color.clear
                    .contentShape(Rectangle())
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("pages")).minX } action: { x in
                        if p == page { moved(CGFloat(p.rawValue) - x / EditOverlay.pageWidth) }
                    }
                    .tag(p)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .coordinateSpace(.named("pages"))
        .frame(width: EditOverlay.pageWidth, height: 197)
        .onChange(of: page) { _, now in
            moved(CGFloat(now.rawValue))
            rested()
        }
    }
}

private struct TrialDrag: View {
    let moved: (CGFloat) -> Void
    let rested: () -> Void
    @State private var base: CGFloat = 0

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 8)
                .onChanged { moved(base - $0.translation.width / EditOverlay.pageWidth) }
                .onEnded { v in
                    let goal = (base - v.predictedEndTranslation.width / EditOverlay.pageWidth).rounded()
                    base = min(2, max(0, min(base + 1, max(base - 1, goal))))
                    withAnimation(.smooth(duration: 0.3)) { moved(base) } completion: { rested() }
                })
            .frame(width: EditOverlay.pageWidth, height: 197)
    }
}
