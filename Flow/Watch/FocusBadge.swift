import SwiftUI

/// Which symbol the Focus shows right now. It is never stored: an old one after a restart would be worse than none.
@MainActor
@Observable
final class FocusNow {
    static let shared = FocusNow()

    private(set) var icon: FocusIcon?
    /// goes up whenever the system says something by itself
    @ObservationIgnored private var told = 0
    /// asking has worked before: then an error means that no Focus with a symbol is on
    @ObservationIgnored private var works = false

    private init() {
        #if targetEnvironment(simulator)
        // for the tests: "-flow.focus work"
        icon = UserDefaults.standard.string(forKey: "flow.focus").flatMap { FocusIcon(rawValue: $0) }
        #endif
    }

    /// the system calls when the Focus changes
    func set(_ new: FocusIcon?) {
        told += 1
        if icon != new { icon = new }
    }

    /// at the start and when the wrist comes up, in case a call was missed
    func look() {
        #if !targetEnvironment(simulator)
        let before = told
        Task {
            var found: FocusIcon?
            do {
                found = try await ShowFocusIcon.current.icon
                if found != nil { works = true }
            } catch {
                guard works else { return }
            }
            // what the system has said meanwhile is newer
            if before == told, icon != found { icon = found }
        }
        #endif
    }
}

/// The symbol at the top of the face, like Apple's: a moon for Nicht stören, a badge for Arbeiten. It lies above the picture
/// of the face, so nothing is drawn again because of it.
struct FocusBadge: View {
    let dimmed: Bool
    /// the light mode is open
    let hidden: Bool
    /// VoiceOver finds it: only on the plain face
    let spoken: Bool

    @State private var shown: FocusIcon?
    @State private var there = 0.0
    @State private var leaving = false

    private typealias F = FocusDesign

    var body: some View {
        ZStack(alignment: .top) {
            if let shown {
                symbol(shown)
                    .transition(.identity)
                    .accessibilityHidden(true)
                if spoken {
                    Color.clear
                        .frame(width: 30, height: F.bottom)
                        .accessibilityElement()
                        .accessibilityLabel("Fokus \(shown.name)")
                }
            }
        }
        // no larger than needed: it lies above a picture that changes 30 times a second
        .frame(width: 162, height: F.bottom)
        .opacity(there)
        .animation(dimmed ? .easeIn(duration: F.dim[2]).delay(F.dim[1]) : .easeOut(duration: F.bright), value: dimmed)
        .opacity(hidden ? 0 : 1)
        .animation(.easeInOut(duration: F.hide), value: hidden)
        .frame(width: 162, height: 197, alignment: .top)
        .allowsHitTesting(false)
        .onAppear { come() }
        .onChange(of: FocusNow.shared.icon) { _, _ in change() }
    }

    @ViewBuilder
    private func symbol(_ icon: FocusIcon) -> some View {
        let look = icon.look, bright = (dimmed ? F.dim[0] : 1) / 255
        let colour = Color(red: Double(look.colour >> 16) * bright, green: Double(look.colour >> 8 & 255) * bright, blue: Double(look.colour & 255) * bright)
        if let path = FocusOutlines.shared?.path(look.symbol) {
            path.fill(colour)
        } else {
            Image(systemName: look.spare)
                .font(.system(size: 12))
                .foregroundStyle(colour)
                .position(x: 81, y: F.bottom - 6)
        }
    }

    /// First the old one goes, then the new one comes. Nobody looks while the watch is dimmed: then it changes at once.
    private func change() {
        // the newest one comes as soon as the old one is gone
        guard !leaving else { return }
        guard shown != nil else { return come() }
        leaving = true
        withAnimation(dimmed ? nil : .easeInOut(duration: F.out)) { there = 0 } completion: {
            leaving = false
            come()
        }
    }

    private func come() {
        shown = FocusNow.shared.icon
        withAnimation(dimmed ? nil : .easeInOut(duration: F.in)) { there = shown == nil ? 0 : 1 }
    }
}
