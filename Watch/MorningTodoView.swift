import SwiftUI
import WatchKit

/// The scrollable morning room checklist, with the residents' last names while the wrist is up (weekdays 07:40-10:30). Tap an item to tick it; ticks last for the day.
struct MorningTodoView: View {
    let now: Date
    @State private var done: Set<Int> = []
    @State private var loadedKey = ""

    /// wrist down / Always On: the screen dims and the names disappear
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        let key = MorningTodo.dayKey(now)
        let names = MorningTodo.names
        VStack(spacing: 4) {
        // the clock stays at the top while the rooms scroll below it
        HStack {
            Text(now.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Spacer()
            Text("\(done.count)/\(MorningTodo.items.count)")
                .font(.system(size: 18, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(done.count == MorningTodo.items.count ? Color.green : Color.secondary)
        }
        .padding(.horizontal, 4)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(MorningTodo.items.indices, id: \.self) { i in
                    Button {
                        if done.contains(i) { done.remove(i) } else { done.insert(i) }
                        UserDefaults.standard.set(Array(done), forKey: key)
                        WKInterfaceDevice.current().play(.click)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: done.contains(i) ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20))
                                .foregroundStyle(done.contains(i) ? Color.green : Color.secondary)
                            let room = MorningTodo.room(MorningTodo.items[i])
                            VStack(alignment: .leading, spacing: 0) {
                                Text(room)
                                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                // the name only while you look at the watch (hidden when the wrist is down)
                                if !dimmed, let name = names[room] {
                                    Text(name)
                                        .font(.system(size: 13, weight: .medium, design: .rounded))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                }
                            }
                            .strikethrough(done.contains(i))
                            .foregroundStyle(done.contains(i) ? Color.secondary : Color.primary)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 8)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)
        }
        }
        .onAppear { load(key) }
        .onChange(of: key) { _, k in load(k) }
    }

    private func load(_ key: String) {
        guard key != loadedKey else { return }
        loadedKey = key
        done = Set((UserDefaults.standard.array(forKey: key) as? [Int]) ?? [])
    }
}
