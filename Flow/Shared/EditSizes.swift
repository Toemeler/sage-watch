import UIKit

/// Where the editor puts the name of an option and the column of colours: calculated from the text sizes, as measured.
enum EditSizes {
    static let screen = CGSize(width: 162, height: 197)
    /// green line and the space inside it
    private static let line: CGFloat = 1.5 + 6.75

    /// the name may be as wide as the straight part of the lower screen edge (corner radius 28)
    static let nameWidth: CGFloat = 162 - 2 * 28 * 1.528665 - 5

    /// the green tag around a name
    static func tag(_ name: String) -> CGSize {
        let text = NSAttributedString(string: name, attributes: [.font: UIFont.systemFont(ofSize: 10, weight: .heavy)])
        let box = text.boundingRect(with: CGSize(width: nameWidth, height: .greatestFiniteMagnitude),
                                    options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        let height = name.isEmpty ? UIFont.systemFont(ofSize: 10, weight: .heavy).lineHeight : box.height
        return CGSize(width: box.width.rounded(.up) + 5, height: height.rounded(.up) + 2.5)
    }

    /// upper edge of the tag: it stands half a point above the lower screen edge
    static func tagTop(_ name: String) -> CGFloat { screen.height - 0.5 - tag(name).height }

    /// upper and lower end of the colour column
    static let column: (top: CGFloat, bottom: CGFloat) = {
        let titles = UIFont.systemFont(ofSize: 14).lineHeight + 11
        let top = ((line + titles) * 2).rounded(.down) / 2
        let bottom = ((tagTop("") - 2 - line) * 2).rounded(.up) / 2
        return (top - 20, bottom + 20)
    }()

    /// size of a colour dot at this distance from the middle of the column (1 = full size)
    static func dot(_ distance: Double) -> Double {
        let half = Double(column.bottom - column.top) / 2
        let u = min(0.9999, max(0, (abs(distance) - 5) / half))
        return pow(1 - min(1, pow(u, 1.61) / 0.89), 1 / 1.61)
    }

    /// long German names may be divided here
    static func dividable(_ name: String) -> String {
        [("DIAMANTSCHWARZ", "DIA-MANT-SCHWARZ"), ("HYAZINTHENBLAU", "HYA-ZIN-THEN-BLAU"), ("CHAMBRAYBLAU", "CHAM-BRAY-BLAU"),
         ("AGAVENGRÜN", "AGA-VEN-GRÜN"), ("KAMELBRAUN", "KA-MEL-BRAUN"), ("KALKSTEIN", "KALK-STEIN"), ("BURGUNDER", "BUR-GUN-DER"),
         ("HELLUMBRA", "HELL-UM-BRA"), ("NAVYBLAU", "NA-VY-BLAU")]
            .reduce(name) { $0.replacingOccurrences(of: $1.0, with: $1.1.replacingOccurrences(of: "-", with: "\u{AD}")) }
    }
}
