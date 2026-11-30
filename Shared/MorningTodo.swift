import Foundation

/// The morning room checklist (which rooms you have been in): shown on the watch on weekdays (Mon-Fri) from 07:40 until 10:30.
/// Ticks are kept per day and start fresh the next morning.
enum MorningTodo {
    static let startMinute = 7 * 60 + 40     // 07:40
    static let endMinute = 10 * 60 + 30      // 10:30 (not included)

    /// the rooms of the Wohngruppe, in order (numbers only, no names on the watch)
    static let items: [String] = (201...220).map { "Zimmer \($0)" }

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
