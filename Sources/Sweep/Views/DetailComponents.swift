import AppKit
import SwiftUI
import SweepCore

struct BarSegment: Identifiable {
    let id: String
    let value: Double
    let color: Color
}

/// A part-to-whole bar: segments in order, a 2 pt gap between them, the rest of the track left empty.
/// Identity is never color alone: every use pairs it with `LegendRow`s that carry the values.
struct SegmentedBar: View {
    let segments: [BarSegment]
    let total: Double
    var height: CGFloat = 10

    private static let gap: CGFloat = 2

    var body: some View {
        GeometryReader { proxy in
            let visible = segments.filter { $0.value > 0 }
            let gaps = Self.gap * CGFloat(max(0, visible.count - 1))
            let usable = max(0, proxy.size.width - gaps)
            HStack(spacing: Self.gap) {
                ForEach(visible) { segment in
                    Rectangle().fill(segment.color)
                        .frame(width: total > 0 ? usable * CGFloat(min(1, segment.value / total)) : 0)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Rectangle().fill(.quaternary))
            .clipShape(Capsule())
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

struct LegendRow: View {
    let color: Color?
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color ?? .clear)
                .overlay(Circle().strokeBorder(.secondary, lineWidth: color == nil ? 1 : 0))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

/// A labelled figure with one line of explanation.
struct StatTile: View {
    let title: String
    let value: String
    var valueStyle: AnyShapeStyle = AnyShapeStyle(.primary)
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                Text(value).font(.headline.monospacedDigit()).foregroundStyle(valueStyle)
            }
            Text(detail).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// One app in a "top consumers" list, with a Quit button when the app can be asked to quit.
struct AppUsageRow: View {
    let usage: AppUsage
    let metric: String
    var metricStyle: AnyShapeStyle = AnyShapeStyle(.primary)
    let canQuit: Bool
    let quit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: usage.bundlePath))
                .resizable().frame(width: 20, height: 20)
                .accessibilityHidden(true)
            Text(usage.name).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(metric).monospacedDigit().foregroundStyle(metricStyle)
            if canQuit {
                Button("Quit", action: quit)
                    .buttonStyle(.link)
                    .help("Asks \(usage.name) to quit. It can still ask you to save open documents.")
                    .accessibilityLabel("Quit \(usage.name)")
            } else {
                Text("Quit").hidden().accessibilityHidden(true)
            }
        }
        .font(.callout)
    }
}

/// A detail page inside the menu bar panel: a back button, a title, scrolling content.
struct DetailPage<Content: View>: View {
    let title: String
    let back: () -> Void
    @ViewBuilder let content: Content

    static var maximumHeight: CGFloat { 560 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: back) {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(.link)
                .keyboardShortcut(.cancelAction)
                Spacer()
            }
            Text(title).font(.title2.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: Self.maximumHeight)
        }
    }
}

struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text).font(.headline).padding(.top, 4)
    }
}
