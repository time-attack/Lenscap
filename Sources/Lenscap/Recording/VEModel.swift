import AppKit
import AVFoundation

// MARK: - Edit state (persisted to `<video>.edit.json`)

struct VEZoom: Codable, Equatable, Identifiable {
    enum Mode: String, Codable { case follow, manual }
    var id = UUID()
    var start: Double
    var end: Double
    var level: Double = 1.5            // 1.0 ... 3.0
    var mode: Mode = .follow
    /// Manual focus point, normalized in source video (0...1, top-left origin).
    var focusX: Double = 0.5
    var focusY: Double = 0.5
    var duration: Double { end - start }
}

enum VEBackgroundKind: String, Codable { case none, gradient, wallpaper, image, color }

enum VEAspect: String, Codable, CaseIterable {
    case auto, landscape, square, vertical, classic
    var title: String {
        switch self {
        case .auto: return "Auto"
        case .landscape: return "Landscape 16:9"
        case .square: return "Square 1:1"
        case .vertical: return "Vertical 9:16"
        case .classic: return "Standard 4:3"
        }
    }
    var ratio: CGFloat? {
        switch self {
        case .auto: return nil
        case .landscape: return 16.0 / 9
        case .square: return 1
        case .vertical: return 9.0 / 16
        case .classic: return 4.0 / 3
        }
    }
}

enum VEResolution: String, Codable, CaseIterable {
    case original, p1080, p720, p480
    var title: String {
        switch self { case .original: return "Original"; case .p1080: return "1080p"; case .p720: return "720p"; case .p480: return "480p" }
    }
    /// Target length of the canvas' short side, nil = keep.
    var shortSide: CGFloat? {
        switch self { case .original: return nil; case .p1080: return 1080; case .p720: return 720; case .p480: return 480 }
    }
}

enum VECursorStyle: Int, Codable { case classic = 0, outlined = 1, dot = 2 }

struct VEEditState: Codable, Equatable {
    var version = 1
    // Trim (seconds in source)
    var trimStart: Double = 0
    var trimEnd: Double = 0          // 0 = until end
    // Zoom
    var zooms: [VEZoom] = []
    var zoomAnimation: Double = 0.6  // ease in/out seconds
    var defaultZoomLevel: Double = 1.5
    // Background
    var bgKind: VEBackgroundKind = .none
    var bgGradient: Int = 0
    var bgWallpaper: Int = 0
    var bgImagePath: String = ""
    var bgColor: String = "#1C1C1E"
    var aspect: VEAspect = .auto
    var padding: Double = 0.08       // fraction of canvas short side
    var cornerRadius: Double = 0.025 // fraction of canvas short side
    var shadow: Double = 0.5         // 0...1
    // Cursor (Studio Mode only)
    var showCursor = true
    var cursorSize: Double = 1.3     // 0.5 ... 3
    var cursorStyle: VECursorStyle = .classic
    var smoothCursor = true
    var pressEffect = true
    var rippleAnimation = false
    // Audio
    var muted = false
    var volume: Double = 1
    // Effects
    var motionBlur = true
    var motionBlurIntensity: Double = 0.5
    // Export
    var resolution: VEResolution = .original

    var hasBackground: Bool { bgKind != .none }

    static func url(for video: URL) -> URL { video.deletingPathExtension().appendingPathExtension("edit.json") }

    static func load(for video: URL) -> VEEditState? {
        guard let d = try? Data(contentsOf: url(for: video)) else { return nil }
        return try? JSONDecoder().decode(VEEditState.self, from: d)
    }

    func save(for video: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(self) { try? d.write(to: VEEditState.url(for: video), options: .atomic) }
    }

    /// Effective trim range clamped to the asset duration.
    func trimRange(duration: Double) -> (Double, Double) {
        let s = max(0, min(trimStart, duration))
        let e = trimEnd <= 0 ? duration : max(s + 0.1, min(trimEnd, duration))
        return (s, e)
    }
}

// MARK: - Original gradient backgrounds

struct VEGradient {
    let colors: [String]
    let angle: CGFloat  // degrees, 0 = left→right, 90 = bottom→top

    static let all: [VEGradient] = [
        VEGradient(colors: ["#FF5E8A", "#8E2DE2"], angle: 315),
        VEGradient(colors: ["#4F46E5", "#C084FC", "#F0ABFC"], angle: 300),
        VEGradient(colors: ["#0B1E5B", "#1D4ED8", "#38BDF8"], angle: 270),
        VEGradient(colors: ["#0F766E", "#34D399", "#A7F3D0"], angle: 315),
        VEGradient(colors: ["#F43F5E", "#FB923C", "#FDE68A"], angle: 315),
        VEGradient(colors: ["#7C3AED", "#EC4899", "#F59E0B"], angle: 330),
        VEGradient(colors: ["#E2E8F0", "#F8FAFC", "#CBD5E1"], angle: 300),
        VEGradient(colors: ["#94A3B8", "#E2E8F0", "#FDE2E4"], angle: 315),
        VEGradient(colors: ["#22D3EE", "#6366F1", "#A855F7"], angle: 300),
        VEGradient(colors: ["#020617", "#1E1B4B", "#4C1D95"], angle: 270),
        VEGradient(colors: ["#14532D", "#65A30D", "#FACC15"], angle: 315),
        VEGradient(colors: ["#831843", "#DB2777", "#F9A8D4"], angle: 290),
        VEGradient(colors: ["#1E293B", "#334155", "#64748B"], angle: 270),
        VEGradient(colors: ["#F97316", "#EF4444", "#7F1D1D"], angle: 300),
        VEGradient(colors: ["#ECFCCB", "#BEF264", "#4ADE80"], angle: 315),
        VEGradient(colors: ["#FEF3C7", "#FDBA74", "#F472B6"], angle: 300),
        VEGradient(colors: ["#0EA5E9", "#14B8A6"], angle: 315),
        VEGradient(colors: ["#312E81", "#7E22CE", "#F472B6"], angle: 330),
        VEGradient(colors: ["#000000", "#3F3F46"], angle: 270),
        VEGradient(colors: ["#FFF7ED", "#FFE4E6", "#E0E7FF"], angle: 315),
    ]

    /// Render into a CGImage of the given pixel size.
    func image(size: CGSize) -> CGImage? {
        let w = max(1, Int(size.width)), h = max(1, Int(size.height))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let cols = colors.map { NSColor(hex: $0).cgColor } as CFArray
        let locs: [CGFloat] = (0..<colors.count).map { CGFloat($0) / CGFloat(max(1, colors.count - 1)) }
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: cols, locations: locs) else { return nil }
        let a = angle * .pi / 180
        let c = CGPoint(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        let r = hypot(CGFloat(w), CGFloat(h)) / 2
        let d = CGPoint(x: cos(a) * r, y: sin(a) * r)
        ctx.drawLinearGradient(g, start: CGPoint(x: c.x - d.x, y: c.y - d.y), end: CGPoint(x: c.x + d.x, y: c.y + d.y),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        // Soft light bloom for depth.
        let bloom = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                               colors: [CGColor(gray: 1, alpha: 0.18), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(bloom, startCenter: CGPoint(x: CGFloat(w) * 0.25, y: CGFloat(h) * 0.8), startRadius: 0,
                               endCenter: CGPoint(x: CGFloat(w) * 0.25, y: CGFloat(h) * 0.8), endRadius: r * 0.9, options: [])
        return ctx.makeImage()
    }
}

enum VEPalette {
    static let plain: [String] = [
        "#000000", "#FFFFFF", "#EF4444", "#F97316", "#F59E0B", "#22C55E", "#3B82F6", "#8B5CF6", "#EC4899",
        "#3F3F46", "#F4F4F5", "#FCA5A5", "#FDBA74", "#FDE68A", "#86EFAC", "#93C5FD", "#C4B5FD", "#F9A8D4",
    ]
}

// MARK: - Source info

struct VESourceInfo {
    let url: URL
    let asset: AVURLAsset
    let duration: Double
    let naturalSize: CGSize          // pixels, after preferred transform
    let fps: Double
    let hasAudio: Bool
    let track: CursorTrack?

    static func load(url: URL) async throws -> VESourceInfo {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let dur = try await asset.load(.duration).seconds
        guard let v = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "Lenscap", code: 10, userInfo: [NSLocalizedDescriptionKey: "No video track"])
        }
        let (size, xf, fps) = try await v.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let r = CGRect(origin: .zero, size: size).applying(xf)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        return VESourceInfo(url: url, asset: asset, duration: max(0.1, dur), naturalSize: CGSize(width: abs(r.width), height: abs(r.height)),
                            fps: fps > 1 ? Double(fps) : 30, hasAudio: !audio.isEmpty, track: CursorTrack.load(for: url))
    }
}

// MARK: - Geometry shared by renderer & UI

enum VEGeometry {
    static func even(_ v: CGFloat) -> CGFloat { max(2, (v / 2).rounded() * 2) }

    /// Canvas pixel size for an aspect preset before resolution scaling.
    static func canvasSize(source: CGSize, aspect: VEAspect) -> CGSize {
        guard let r = aspect.ratio else { return CGSize(width: even(source.width), height: even(source.height)) }
        let long = max(source.width, source.height)
        if r >= 1 { return CGSize(width: even(long), height: even(long / r)) }
        return CGSize(width: even(long * r), height: even(long))
    }

    /// Scale a canvas to an export resolution (never upscales).
    static func scaled(_ canvas: CGSize, resolution: VEResolution, maxLong: CGFloat = 4096) -> CGSize {
        var k: CGFloat = 1
        if let s = resolution.shortSide { k = min(1, s / min(canvas.width, canvas.height)) }
        k = min(k, maxLong / max(canvas.width, canvas.height))
        return CGSize(width: even(canvas.width * k), height: even(canvas.height * k))
    }

    /// Where the (unzoomed) video sits inside the canvas, CI coords (bottom-left origin).
    static func contentRect(canvas: CGSize, source: CGSize, state: VEEditState) -> CGRect {
        let pad = state.hasBackground ? CGFloat(state.padding) * min(canvas.width, canvas.height) : 0
        let avail = CGRect(origin: .zero, size: canvas).insetBy(dx: pad, dy: pad)
        let k = min(avail.width / source.width, avail.height / source.height)
        let w = source.width * k, h = source.height * k
        return CGRect(x: avail.midX - w / 2, y: avail.midY - h / 2, width: w, height: h)
    }
}

// MARK: - Zoom timing

enum VEZoomMath {
    static func ease(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

    /// Zoom progress 0...1 for a segment at time t (with ramp in/out).
    static func progress(_ z: VEZoom, t: Double, ramp: Double) -> Double {
        guard t >= z.start, t <= z.end else { return 0 }
        let d = min(ramp, z.duration / 2)
        if d <= 0.001 { return 1 }
        if t < z.start + d { return ease((t - z.start) / d) }
        if t > z.end - d { return ease((z.end - t) / d) }
        return 1
    }

    /// Smart zooms from clusters of clicks in a cursor track (seconds in source).
    static func autoZooms(track: CursorTrack, duration: Double, level: Double, existing: [VEZoom]) -> [VEZoom] {
        let clicks = track.events.filter { $0.kind == .down || $0.kind == .rightDown }.map(\.t).sorted()
        guard !clicks.isEmpty else { return existing }
        var clusters: [(Double, Double)] = []
        for c in clicks {
            if let last = clusters.last, c - last.1 < 2.5 { clusters[clusters.count - 1].1 = c } else { clusters.append((c, c)) }
        }
        var out = existing
        for (a, b) in clusters {
            let s = max(0, a - 0.9), e = min(duration, b + 1.6)
            if e - s < 0.8 { continue }
            if out.contains(where: { $0.start < e && $0.end > s }) { continue }
            out.append(VEZoom(start: s, end: e, level: level, mode: .follow))
        }
        return out.sorted { $0.start < $1.start }
    }
}
