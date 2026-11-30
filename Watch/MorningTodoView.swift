import SwiftUI
import WatchKit

/// The scrollable morning checklist (weekdays 07:40-10:30). Tap an item to tick it; ticks last for the day.
struct MorningTodoView: View {
    let now: Date
    @State private var done: Set<Int> = []
    @State private var loadedKey = ""

    var body: some View {
        let key = MorningTodo.dayKey(now)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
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
                            Text(MorningTodo.items[i])
                                .font(.system(size: 16, weight: .medium, design: .rounded))
                                .strikethrough(done.contains(i))
                                .foregroundStyle(done.contains(i) ? Color.secondary : Color.primary)
                                .multilineTextAlignment(.leading)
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
        .onAppear { load(key) }
        .onChange(of: key) { _, k in load(k) }
    }

    private func load(_ key: String) {
        guard key != loadedKey else { return }
        loadedKey = key
        done = Set((UserDefaults.standard.array(forKey: key) as? [Int]) ?? [])
    }
}
