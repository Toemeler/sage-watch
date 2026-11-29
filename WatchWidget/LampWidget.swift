import SwiftUI
import WidgetKit

/// The watch-face complication: a lamp button that is always there. Tapping it opens Sage with
/// sagedata://lamp/toggle, which switches Tom's lamp at once (the app is already running for the probe,
/// so it opens quickly).
struct LampEntry: TimelineEntry {
    let date: Date
}

struct LampProvider: TimelineProvider {
    func placeholder(in context: Context) -> LampEntry { LampEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (LampEntry) -> Void) { completion(LampEntry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<LampEntry>) -> Void) {
        completion(Timeline(entries: [LampEntry(date: .now)], policy: .never))
    }
}

struct LampComplicationView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCorner:
            Image(systemName: "lightbulb.fill")
                .font(.system(size: 20, weight: .semibold))
                .widgetLabel("Lamp")
        case .accessoryRectangular:
            HStack(spacing: 8) {
                Image(systemName: "lightbulb.fill").font(.system(size: 24, weight: .semibold))
                VStack(alignment: .leading, spacing: 0) {
                    Text("Lamp").font(.headline)
                    Text("Tap to switch").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        case .accessoryInline:
            Label("Lamp", systemImage: "lightbulb.fill")
        default:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "lightbulb.fill").font(.system(size: 22, weight: .semibold))
            }
        }
    }
}

@main
struct LampWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SageLamp", provider: LampProvider()) { _ in
            LampComplicationView()
                .widgetURL(URL(string: "sagedata://lamp/toggle?target=all"))
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Lamp")
        .description("Switches your lamp on or off.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}
