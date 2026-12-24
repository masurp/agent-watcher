import AppKit
import SwiftUI

/// The smoked glass behind the panel and the dashboard: macOS blurs whatever is behind the window, and a dark tint on top
/// keeps the red and yellow text readable even over a white document.
/// With "Reduce transparency" on (System Settings, Accessibility) macOS makes the material opaque.
struct GlassBackground: View {
    /// Offscreen snapshots have no desktop to blur; they get a painted stand-in,
    /// running from a bright window behind the glass to a dark one.
    var live = true

    var body: some View {
        ZStack {
            if live {
                BehindWindowBlur()
            } else {
                LinearGradient(colors: [Color(white: 0.42), Color(red: 0.16, green: 0.15, blue: 0.22)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            LinearGradient(colors: [Theme.backgroundBottom.opacity(0.45), Theme.backgroundTop.opacity(0.52)],
                           startPoint: .top, endPoint: .bottom)
            // Light catching the upper edge of the pane.
            LinearGradient(colors: [Color.white.opacity(0.05), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 90).frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active        // stay glass when another app has the focus
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// A row of choices on one shared track, the way every page picks what it shows.
struct Segments<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 2, content: content)
            .padding(3)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

struct SegmentButton: View {
    let title: String
    var icon: String? = nil
    var dot: Color? = nil
    /// Whether the dot shows its colour; by default it follows the selection.
    var dotOn: Bool? = nil
    let selected: Bool
    /// Share the track's width equally instead of hugging the title.
    var fills = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon) }
                if let dot { Circle().fill(dotOn ?? selected ? dot : Color.white.opacity(0.25)).frame(width: 7, height: 7) }
                Text(title).lineLimit(1).fixedSize(horizontal: !fills, vertical: false)
            }
            .font(.system(size: 11, weight: .semibold))
            .frame(maxWidth: fills ? .infinity : nil)
            .padding(.horizontal, fills ? 0 : 10).padding(.vertical, 5)
            .foregroundStyle(selected ? Color.white : Theme.quiet)
            .background(selected ? Color.white.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(selected ? Color.white.opacity(0.18) : .clear, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The mark and name at the top of the panel and the dashboard.
struct AppTitle: View {
    var body: some View {
        HStack(spacing: 9) {
            SessionRowsMark().frame(width: 26, height: 26)
            Text("AGENT WATCHER")
                .font(.system(size: 18, weight: .heavy, design: .monospaced)).kerning(2)
                .foregroundStyle(Theme.title).lineLimit(1).fixedSize()
        }
    }
}

/// Unfolds the rest of a list that shows only its first entries.
struct MoreButton: View {
    @Binding var expanded: Bool
    let more: String

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
                Text(expanded ? "Show fewer" : more)
            }
            .font(.system(size: 10)).foregroundStyle(Theme.dim).padding(.vertical, 2).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
