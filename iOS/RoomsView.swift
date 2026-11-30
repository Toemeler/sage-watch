import SwiftUI

/// iPhone: the residents' last names per room, for the watch's morning room checklist.
/// Stored only on the iPhone and the watch.
struct RoomsView: View {
    @State private var names: [String: String] = MorningTodo.names

    var body: some View {
        Form {
            Section {
                ForEach(MorningTodo.items, id: \.self) { item in
                    let room = MorningTodo.room(item)
                    HStack {
                        Text(room).monospacedDigit().frame(width: 44, alignment: .leading)
                        TextField("Last name", text: Binding(
                            get: { names[room] ?? "" },
                            set: { names[room] = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
                        ))
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                    }
                }
            } footer: {
                Text("Shown on the watch next to the room number (weekdays 07:40–10:30), only while you look at it. Stays on your iPhone and watch.")
            }
        }
        .navigationTitle("Rooms")
        .onDisappear(perform: save)
        .toolbar { Button("Send to watch", action: save) }
    }

    private func save() {
        MorningTodo.names = names
        GestureLab.shared.pushLamp()
    }
}
