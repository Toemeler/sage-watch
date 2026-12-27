import SwiftUI

/// What the battery log says, in a few lines, and the button that shares the file.
struct FlowBattery: View {
    static let days = 7

    let summary: FlowSummary?
    let file: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Akku der Uhr").font(.headline)
            if let s = summary {
                if let last = s.last {
                    Text("Letzte \(Self.days) Tage, Stand \(last.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: Self.german)))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                VStack(spacing: 10) {
                    row("Mit Sage Flow", s.front, s.front.perHour)
                    row("Bildschirm an", s.awake, s.awake.estimate, part: true)
                    row("Always-On", s.still, s.still.estimate, part: true)
                }
                Divider()
                if s.background.hours >= 0.1 {
                    row("Im Hintergrund", s.background, s.background.perHour)
                    note("Sage Flow ist nicht zu sehen, die Trainingssitzung läuft aber weiter.")
                }
                row("Ohne Sage Flow", s.without, s.without.perHour)
                note("Zählt nur, wenn Sage Flow ganz beendet ist. Welches Zifferblatt dann lief, weiß die App nicht.")
                Divider()
                note("Zeiten am Ladegerät zählen nicht. Werte mit ca. sind geschätzt.")
                ShareLink(item: file) {
                    Label("Protokoll teilen", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            } else {
                note("Noch keine Werte. Die Uhr schreibt sie von selbst mit. Öffne Sage Flow auf der Uhr und lass diese App dabei kurz offen.")
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(white: 0.1)))
    }

    private func row(_ name: String, _ use: FlowSummary.Use, _ value: Double?, part: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(Self.time(use.hours)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let value {
                Text((part ? "ca. " : "") + Self.percent(value)).monospacedDigit()
            } else {
                Text("zu wenig Werte").foregroundStyle(.tertiary)
            }
        }
        .font(part ? .subheadline : .body)
        .padding(.leading, part ? 14 : 0)
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    static let german = Locale(identifier: "de_DE")

    static func percent(_ perHour: Double) -> String {
        perHour.formatted(.number.precision(.fractionLength(1)).locale(german)) + " % pro Std."
    }

    static func time(_ hours: Double) -> String {
        let minutes = Int((hours * 60).rounded())
        return minutes < 60 ? "\(minutes) Min." : "\(minutes / 60) Std. \(minutes % 60) Min."
    }
}
