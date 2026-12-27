import SwiftUI

/// The iPhone app brings the face to the watch, shows what it looks like, passes on what the watch tells the lamp, and shows
/// what the battery log of the watch says.
@main
struct FlowPhoneApp: App {
    /// also when the system starts the app in the background, because the watch asks for the lamp or sends its log
    init() {
        FlowPhoneLink.shared.begin()
        FlowInbox.shared.begin()
    }

    var body: some Scene {
        WindowGroup { PhoneScreen() }
    }
}

private struct PhoneScreen: View {
    @StateObject private var preview = Preview()
    @ObservedObject private var inbox = FlowInbox.shared
    @Environment(\.scenePhase) private var phase
    @State private var lamp = false

    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    var body: some View {
        ScrollView { content }
            .preferredColorScheme(.dark)
            .onAppear {
                preview.run()
                inbox.ask()
            }
            .onChange(of: phase) { _, now in
                now == .active ? preview.run() : preview.pause()
                if now == .active { inbox.ask() }
            }
            .sheet(isPresented: $lamp) { FlowLampPage(bulb: .mine) }
            .modifier(SwitchScan(page: $lamp))
    }

    private var content: some View {
        VStack(spacing: 24) {
            Group {
                if let image = preview.image {
                    Image(decorative: image, scale: 2).resizable()
                } else {
                    Color.black
                }
            }
            .frame(width: 243, height: 295.5)
            .clipShape(RoundedRectangle(cornerRadius: 42, style: .continuous))
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 54, style: .continuous).fill(Color(white: 0.1)))
            Text("Öffne Sage Flow auf der Apple Watch.")
            Text("Zum Ändern lange auf das Zifferblatt drücken, dann Bearbeiten.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button { lamp = true } label: {
                HStack {
                    Label("Licht", systemImage: "lightbulb").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(18)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(white: 0.1)))
            }
            .buttonStyle(.plain)
            FlowBattery(summary: inbox.summary, file: inbox.file.url)
            Text("Build \(build)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding()
    }
}

@MainActor
private final class Preview: ObservableObject {
    @Published var image: CGImage?
    private let engine = FlowEngine()

    init() {
        engine.show = { [weak self] picture in
            MainActor.assumeIsolated { self?.image = picture }
        }
    }

    func run() { engine.run() }
    func pause() { engine.pause() }
}
