import AppIntents
import SwiftUI

/// The symbols of the Focus modes, in the order of the original ("kinds" in design.json).
enum FocusIcon: String, AppEnum, CaseIterable {
    case moon, work, sleep, personal, driving, fitness, reading, gaming, mindfulness

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Symbol"
    static var caseDisplayRepresentations: [FocusIcon: DisplayRepresentation] = [
        .moon: DisplayRepresentation(title: "Nicht stören", image: .init(systemName: "moon.fill")),
        .work: DisplayRepresentation(title: "Arbeiten", image: .init(systemName: "lanyardcard.fill")),
        .sleep: DisplayRepresentation(title: "Schlafen", image: .init(systemName: "bed.double.fill")),
        .personal: DisplayRepresentation(title: "Persönlich", image: .init(systemName: "person.fill")),
        .driving: DisplayRepresentation(title: "Fahren", image: .init(systemName: "car.fill")),
        .fitness: DisplayRepresentation(title: "Fitness", image: .init(systemName: "figure.run")),
        .reading: DisplayRepresentation(title: "Lesen", image: .init(systemName: "book.closed.fill")),
        .gaming: DisplayRepresentation(title: "Spielen", image: .init(systemName: "gamecontroller.fill")),
        .mindfulness: DisplayRepresentation(title: "Achtsamkeit", image: .init(systemName: "camera.macro")),
    ]

    /// Apple's own symbol (its outline is only in the private file), one that every app may use instead, and the colour
    var look: (symbol: String, spare: String, colour: Int) {
        switch self {
        case .moon: return ("moon.fill", "moon.fill", 0x6D7CFF)
        case .work: return ("person.lanyardcard.fill", "lanyardcard.fill", 0x00D2E0)
        case .sleep: return ("bed.double.fill", "bed.double.fill", 0x6D7CFF)
        case .personal: return ("person.fill", "person.fill", 0xDB34F2)
        case .driving: return ("car.fill", "car.fill", 0x6D7CFF)
        case .fitness: return ("figure.run", "figure.run", 0x30D158)
        case .reading: return ("book.closed.fill", "book.closed.fill", 0xFF9230)
        case .gaming: return ("rocket.fill", "gamecontroller.fill", 0x0091FF)
        case .mindfulness: return ("apple.mindfulness", "camera.macro", 0x00DAC3)
        }
    }

    var name: String { Self.caseDisplayRepresentations[self].map { String(localized: $0.title) } ?? rawValue }
}

/// The numbers of the original ("focus" in design.json). Seconds, points, 0...1.
enum FocusDesign {
    /// lower edge of the symbol
    static let bottom = 16.0
    static let `in` = 0.6667
    static let out = 0.3333
    /// while the light mode is open
    static let hide = 0.3
    /// always-on: so bright, after so long, within so long; and back
    static let dim = [0.7843, 0.6667, 1.1667]
    static let bright = 0.5
}

/// An app cannot ask which Focus is on. But the user can add Sage Flow to a Focus on the iPhone (Einstellungen > Fokus >
/// Filter hinzufügen) and pick a symbol. The system then tells the watch app, also when the Focus ends.
/// It is in both apps: the list on the iPhone shows it because of the iPhone app, the watch finds it in the watch app.
struct ShowFocusIcon: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Symbol zeigen"
    static var description: IntentDescription? = IntentDescription("Zeigt dieses Symbol oben auf dem Zifferblatt, solange der Fokus an ist.")

    /// Without a default on purpose: the default is what comes when the Focus ends.
    @Parameter(title: "Symbol")
    var icon: FocusIcon?

    var displayRepresentation: DisplayRepresentation {
        icon.flatMap { FocusIcon.caseDisplayRepresentations[$0] } ?? DisplayRepresentation(title: "Kein Symbol")
    }

    static func suggestedFocusFilters(for context: FocusFilterSuggestionContext) async -> [ShowFocusIcon] {
        [FocusIcon.moon, .work].map { icon in
            let filter = ShowFocusIcon()
            filter.icon = icon
            return filter
        }
    }

    func perform() async throws -> some IntentResult {
        #if os(watchOS)
        await FocusNow.shared.set(icon)
        #endif
        return .result()
    }
}

/// Apple's outlines from a private file in the app ("symbols.json"). The file is not part of this repository. Without it
/// the symbols every app may use are shown.
struct FocusOutlines {
    struct Outline: Decodable {
        /// the size it is laid out with
        var w: Double
        var h: Double
        /// closed curves: where one starts, then a line to a point (2 numbers) or a curve (6 numbers)
        var parts: [[[Double]]]
    }

    static let shared = Bundle.main.url(forResource: "symbols", withExtension: "json").flatMap { try? Data(contentsOf: $0) }.flatMap(FocusOutlines.init)

    private let all: [String: Outline]

    init?(_ data: Data) {
        guard let all = try? JSONDecoder().decode([String: Outline].self, from: data) else { return nil }
        for part in all.values.flatMap({ $0.parts }) {
            guard part.first?.count == 2, part.allSatisfy({ $0.count == 2 || $0.count == 6 }) else { return nil }
        }
        self.all = all
    }

    /// at its place on the face, 162 x 197 points
    func path(_ name: String) -> Path? {
        guard let o = all[name] else { return nil }
        let x = ((81 - o.w / 2) * 2).rounded() / 2, y = FocusDesign.bottom - o.h
        func at(_ q: [Double], _ i: Int) -> CGPoint { CGPoint(x: x + q[i], y: y + q[i + 1]) }
        return Path { p in
            for part in o.parts {
                p.move(to: at(part[0], 0))
                for q in part.dropFirst() {
                    if q.count == 2 { p.addLine(to: at(q, 0)) } else { p.addCurve(to: at(q, 4), control1: at(q, 0), control2: at(q, 2)) }
                }
                p.closeSubpath()
            }
        }
    }
}
