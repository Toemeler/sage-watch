import Foundation

/// The morning room checklist (which rooms you have been in): shown on the watch on weekdays (Mon-Fri) from 07:40 until 10:30.
/// Ticks are kept per day and start fresh the next morning.
enum MorningTodo {
    static let startMinute = 7 * 60 + 40     // 07:40
    static let endMinute = 10 * 60 + 30      // 10:30 (not included)

    /// the rooms of the Wohngruppe, in order (numbers only, no names on the watch)
    static let items: [String] = (201...220).map { "Zimmer \($0)" }

    /// the first 3 letters of each resident's last name per room (only these short forms are in the public code).
    /// A name entered on the iPhone (Rooms page) replaces the one here.
    static let defaultNames: [String: String] = [
        "201": "Bre", "202": "Zeh", "203": "Gug", "204": "Osw", "205": "Fre",
        "206": "Jen", "207": "Brö", "208": "Hod", "209": "Mes", "210": "Sch",
        "211": "Hir", "212": "Mar", "213": "Por", "214": "Mes", "215": "Stö",
        "216": "Zbi", "217": "Gas", "218": "Leu", "219": "Spa", "220": "Roh"
    ]

    static let namesKey = "morningTodo.names"

    static var names: [String: String] {
        get { defaultNames.merging(UserDefaults.standard.dictionary(forKey: namesKey) as? [String: String] ?? [:]) { _, own in own } }
        set { UserDefaults.standard.set(newValue, forKey: namesKey) }
    }

    /// the room number of an item ("Zimmer 201" -> "201")
    static func room(_ item: String) -> String {
        item.split(separator: " ").last.map(String.init) ?? item
    }

    /// true on Monday-Friday between 07:40 and 10:30
    static func isActive(_ date: Date, calendar: Calendar = .current) -> Bool {
        let weekday = calendar.component(.weekday, from: date)   // 1 = Sunday, 7 = Saturday
        guard (2...6).contains(weekday) else { return false }
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return minute >= startMinute && minute < endMinute
    }

    /// the key the day's ticks are saved under, e.g. "morningTodo.2026-11-30"
    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "morningTodo.%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
