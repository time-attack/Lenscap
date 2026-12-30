import AppKit
import ScreenCaptureKit

/// Wallpaper used to hide desktop icons and behind window screenshots (Settings → Wallpaper).
/// Built-in wallpapers are original, generated in code: layered soft gradient blobs and wave bands.
@MainActor
enum Wallpapers {
    struct Style {
        let name: String
        let base: [String]        // linear gradient stops (top-left → bottom-right)
        let blobs: [String]       // soft radial highlights
        let waves: [String]       // translucent wave bands
        let seed: UInt64
    }

    static let styles: [Style] = [
        Style(name: "Dusk", base: ["#1B1446", "#3B1F7A", "#7A2E8E"], blobs: ["#FF7AB6", "#6C63FF", "#FFB36B"], waves: ["#FFFFFF"], seed: 11),
        Style(name: "Lagoon", base: ["#03324A", "#0C6E8A", "#2BB3A3"], blobs: ["#7CF2D4", "#1E90FF", "#B9FFF0"], waves: ["#E8FFFB"], seed: 23),
        Style(name: "Ember", base: ["#2A0A0A", "#8A1F11", "#F05A28"], blobs: ["#FFC857", "#FF6B6B", "#FF9F1C"], waves: ["#FFE5C2"], seed: 37),
        Style(name: "Meadow", base: ["#0E3B2E", "#2F7D4F", "#A7D676"], blobs: ["#F4F1A1", "#5ED39B", "#C7F0A8"], waves: ["#F6FFE8"], seed: 41),
        Style(name: "Glacier", base: ["#DDE8F7", "#A9C5EE", "#6F8FD8"], blobs: ["#FFFFFF", "#B7A6F7", "#8FD3FF"], waves: ["#FFFFFF"], seed: 53),
        Style(name: "Midnight", base: ["#05060F", "#0F1A3D", "#1D2E6E"], blobs: ["#3D5AFE", "#00B8D4", "#7C4DFF"], waves: ["#9FB4FF"], seed: 67),
        Style(name: "Peach", base: ["#FFE3D3", "#FFB4A2", "#E5989B"], blobs: ["#FFF3B0", "#FF8FAB", "#FFD6A5"], waves: ["#FFFFFF"], seed: 71),
        Style(name: "Aurora", base: ["#071A2B", "#0B3B4F", "#123A5E"], blobs: ["#3CFFB0", "#8A5CFF", "#29D3FF"], waves: ["#C6FFE9"], seed: 83),
        Style(name: "Sand", base: ["#F3E9DC", "#E0C9A6", "#B8936A"], blobs: ["#FFF8EE", "#D9A066", "#F1D3A1"], waves: ["#FFFFFF"], seed: 97),
        Style(name: "Orchid", base: ["#2B0B3F", "#6A1B9A", "#C2185B"], blobs: ["#FF80AB", "#B388FF", "#FFD180"], waves: ["#FFE6F2"], seed: 101),
    ]

    static var builtinCount: Int { styles.count }
    static func name(_ i: Int) -> String { styles[(i % styles.count + styles.count) % styles.count].name }

    private static var cache: [String: CGImage] = [:]
    /// Last real desktop wallpaper captured from the wallpaper layer (handles dynamic wallpapers).
    private static var desktopCapture: [CGDirectDisplayID: CGImage] = [:]

    static func builtin(_ i: Int, size: CGSize) -> CGImage? {
        let w = max(8, Int(size.width)), h = max(8, Int(size.height))
        let key = "\(i)-\(w)x\(h)"
        if let c = cache[key] { return c }
        guard let img = render(styles[(i % styles.count + styles.count) % styles.count], width: w, height: h) else { return nil }
        if cache.count > 40 { cache.removeAll() }
        cache[key] = img
        return img
    }

    /// Wallpaper for a screen honoring Settings → Wallpaper (synchronous; desktop mode uses the last layer capture or the file).
    static func current(for screen: NSScreen) -> CGImage? {
        let px = CGSize(width: screen.frame.width * screen.backingScaleFactor, height: screen.frame.height * screen.backingScaleFactor)
        switch Prefs.string(PrefKey.wallpaperMode) {
        case "builtin": return builtin(Prefs.int(PrefKey.wallpaperBuiltin), size: px)
        case "image":
            let path = (Prefs.string(PrefKey.wallpaperImagePath) as NSString).expandingTildeInPath
            if let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
               let img = CGImageSourceCreateImageAtIndex(src, 0, nil) { return img }
            return builtin(0, size: px)
        case "color": return solid(NSColor(hex: Prefs.string(PrefKey.wallpaperColor)), size: px)
        default:
            return desktopCapture[screen.displayID] ?? ImageUtil.wallpaper(for: screen) ?? builtin(0, size: px)
        }
    }

    /// Like `current(for:)` but, in desktop mode, first captures the live wallpaper layer (dynamic wallpapers included).
    static func currentAsync(for screen: NSScreen) async -> CGImage? {
        if Prefs.string(PrefKey.wallpaperMode) == "desktop" || Prefs.string(PrefKey.wallpaperMode).isEmpty,
           let img = await captureWallpaperLayer(screen) {
            desktopCapture[screen.displayID] = img
            return img
        }
        return current(for: screen)
    }

    static func captureWallpaperLayer(_ screen: NSScreen) async -> CGImage? {
        guard ScreenCapturer.hasPermission, let content = try? await ScreenCapturer.content(),
              let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { return nil }
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        let layer = content.windows.filter { $0.windowLayer < iconLevel && $0.frame.intersects(display.frame)
            && $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier }
        guard !layer.isEmpty else { return nil }
        let filter = SCContentFilter(display: display, including: layer)
        let cfg = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        cfg.width = Int(CGFloat(display.width) * scale)
        cfg.height = Int(CGFloat(display.height) * scale)
        cfg.showsCursor = false
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    static func solid(_ c: NSColor, size: CGSize) -> CGImage? {
        guard let ctx = ImageUtil.context(width: max(8, Int(size.width / 8)), height: max(8, Int(size.height / 8))) else { return nil }
        ctx.setFillColor(c.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        return ctx.makeImage()
    }

    // MARK: rendering

    private struct RNG { var s: UInt64; mutating func next() -> CGFloat { s = s &* 6364136223846793005 &+ 1442695040888963407; return CGFloat((s >> 33) % 10_000) / 10_000 } }

    private static func render(_ st: Style, width w: Int, height h: Int) -> CGImage? {
        guard let ctx = ImageUtil.context(width: w, height: h) else { return nil }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let W = CGFloat(w), H = CGFloat(h), D = max(W, H)
        var rng = RNG(s: st.seed)

        // Base diagonal gradient.
        let baseColors = st.base.map { NSColor(hex: $0).cgColor } as CFArray
        let locs: [CGFloat] = (0..<st.base.count).map { CGFloat($0) / CGFloat(max(1, st.base.count - 1)) }
        if let g = CGGradient(colorsSpace: cs, colors: baseColors, locations: locs) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }

        // Soft radial blobs.
        for round in 0..<2 {
            for hex in st.blobs {
                let c = NSColor(hex: hex)
                let center = CGPoint(x: rng.next() * W, y: rng.next() * H)
                let r = D * (0.28 + rng.next() * 0.32) * (round == 0 ? 1 : 0.6)
                let a: CGFloat = round == 0 ? 0.55 : 0.35
                let colors = [c.withAlphaComponent(a).cgColor, c.withAlphaComponent(a * 0.45).cgColor, c.withAlphaComponent(0).cgColor] as CFArray
                if let g = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 0.45, 1]) {
                    ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: r, options: [])
                }
            }
        }

        // Translucent flowing wave bands.
        for (i, hex) in (st.waves + st.waves + st.waves).enumerated() {
            let c = NSColor(hex: hex)
            let baseY = H * (0.25 + 0.22 * CGFloat(i)) + (rng.next() - 0.5) * H * 0.1
            let amp = H * (0.06 + rng.next() * 0.08)
            let phase = rng.next() * .pi * 2
            let freq = 0.8 + rng.next() * 0.9
            let thick = H * (0.10 + rng.next() * 0.12)
            let path = CGMutablePath()
            let steps = 64
            path.move(to: CGPoint(x: 0, y: baseY + amp * sin(phase)))
            for s in 1...steps {
                let x = W * CGFloat(s) / CGFloat(steps)
                path.addLine(to: CGPoint(x: x, y: baseY + amp * sin(phase + freq * .pi * 2 * x / W)))
            }
            for s in stride(from: steps, through: 0, by: -1) {
                let x = W * CGFloat(s) / CGFloat(steps)
                path.addLine(to: CGPoint(x: x, y: baseY + thick + amp * 0.7 * sin(phase + 0.6 + freq * .pi * 2 * x / W)))
            }
            path.closeSubpath()
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            let colors = [c.withAlphaComponent(0.0).cgColor, c.withAlphaComponent(0.16).cgColor, c.withAlphaComponent(0.03).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 0.5, 1]) {
                ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: baseY - amp), end: CGPoint(x: W, y: baseY + thick + amp), options: [])
            }
            ctx.restoreGState()
        }

        // Gentle vignette for depth.
        let vc = [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.withAlphaComponent(0.22).cgColor] as CFArray
        if let g = CGGradient(colorsSpace: cs, colors: vc, locations: [0.55, 1]) {
            let c = CGPoint(x: W / 2, y: H / 2)
            ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: D * 0.75, options: [.drawsAfterEndLocation])
        }
        return ctx.makeImage()
    }
}
