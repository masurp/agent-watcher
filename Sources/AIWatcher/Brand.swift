import AppKit
import SwiftUI

/// The app's mark: the session list in miniature. Each row is an agent, with a
/// status dot and a context bar: red is working, yellow needs a look, grey is
/// idle. The app icon, menu bar glyph and panel header are all drawn from it.
struct SessionRowsMark: View {
    enum Style { case color, menu }
    var style: Style = .color
    /// Which rows are lit, top to bottom. The menu bar glyph uses this to show
    /// state (an unlit row is grey); the full mark shows working, look, idle.
    var lit: [Bool] = [true, true, false]

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height) / 1000
            let ox = (size.width - 1000 * s) / 2, oy = (size.height - 1000 * s) / 2
            let small = style == .menu
            let colors: [Color] = [Theme.accent, Theme.warn, Color.white.opacity(0.32)]
            let fills = [0.85, 0.55, 0.35]
            // Thicker strokes and wider gaps at menu bar size, where 1 px matters.
            let (dot, barH, gap, top): (Double, Double, Double, Double) = small ? (95, 110, 330, 170) : (72, 64, 230, 270)
            for i in 0..<3 {
                let y = top + Double(i) * gap
                let on = lit[i]
                let color = on ? colors[i] : colors[2]
                let dotRect = CGRect(x: ox + (200 - dot) * s, y: oy + (y - dot) * s, width: 2 * dot * s, height: 2 * dot * s)
                ctx.fill(Path(ellipseIn: dotRect), with: .color(color))
                let track = CGRect(x: ox + 330 * s, y: oy + (y - barH / 2) * s, width: 520 * s, height: barH * s)
                if !small {
                    ctx.fill(Path(roundedRect: track, cornerRadius: barH / 2 * s), with: .color(Color.white.opacity(0.12)))
                }
                var fill = track
                fill.size.width *= small ? (on ? 1 : 0.55) : fills[i]
                ctx.fill(Path(roundedRect: fill, cornerRadius: barH / 2 * s), with: .color(color))
            }
        }
    }
}

/// The app icon: the mark on a dark squircle, on Apple's icon grid
/// (an 824-point body centred in 1024).
struct AppIconView: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.18, green: 0.18, blue: 0.19),
                                              Color(red: 0.07, green: 0.07, blue: 0.08)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 185, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 4))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
            SessionRowsMark().frame(width: 600, height: 600)
        }
        .frame(width: 1024, height: 1024)
    }
}

enum Brand {
    struct MenuState: Hashable { var working: Bool; var attention: Bool }
    private static var cache: [MenuState: NSImage] = [:]

    /// Menu bar glyph: the mark on a small dark tile, like a miniature app icon,
    /// so it reads the same on light and dark menu bars. The top row turns red
    /// while an agent works, the middle one yellow when a session needs a look.
    @MainActor static func menuImage(working: Bool, attention: Bool) -> NSImage {
        let key = MenuState(working: working, attention: attention)
        if let img = cache[key] { return img }
        let tile = ZStack(alignment: .topLeading) {
            ZStack {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.2, green: 0.2, blue: 0.21),
                                                  Color(red: 0.08, green: 0.08, blue: 0.09)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                SessionRowsMark(style: .menu, lit: [working, attention, false])
                    .frame(width: 13, height: 13)
            }
            .frame(width: 18, height: 18)
            .padding(.top, 3)
            // "Needs a look": a yellow exclamation badge on the tile's corner.
            if attention {
                ZStack {
                    Circle().fill(Theme.warn)
                    Circle().strokeBorder(Color(red: 0.08, green: 0.08, blue: 0.09), lineWidth: 1)
                    Text("!").font(.system(size: 8, weight: .black)).foregroundStyle(Color(red: 0.1, green: 0.1, blue: 0.1))
                }
                .frame(width: 10, height: 10)
                .offset(x: 13, y: 0)
            }
        }
        .frame(width: 23, height: 21, alignment: .topLeading)
        let r = ImageRenderer(content: tile)
        r.scale = 2
        let img = r.nsImage ?? NSImage()
        img.size = NSSize(width: 23, height: 21)
        img.isTemplate = false
        cache[key] = img
        return img
    }

    /// Writes AppIcon.iconset (every size iconutil wants) into `folder`.
    @MainActor static func writeIconset(to folder: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = base * scale
                let r = ImageRenderer(content: AppIconView())
                r.scale = CGFloat(px) / 1024
                guard let cg = r.cgImage,
                      let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
                try png.write(to: URL(fileURLWithPath: folder + "/" + name))
            }
        }
    }
}
