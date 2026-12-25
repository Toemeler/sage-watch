import SwiftUI

/// The iPhone app only brings the face to the watch, and shows what it looks like.
@main
struct FlowPhoneApp: App {
    var body: some Scene {
        WindowGroup { PhoneScreen() }
    }
}

private struct PhoneScreen: View {
    @StateObject private var preview = Preview()
    @Environment(\.scenePhase) private var phase

    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    var body: some View {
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
            Text("Build \(build)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding()
        .preferredColorScheme(.dark)
        .onAppear { preview.run() }
        .onChange(of: phase) { _, now in now == .active ? preview.run() : preview.pause() }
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
