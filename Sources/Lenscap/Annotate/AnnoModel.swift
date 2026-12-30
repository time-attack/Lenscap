import AppKit
import UniformTypeIdentifiers

// MARK: - Tools

enum AnnoTool: String, CaseIterable {
    case select, arrow, line, rect, filledRect, ellipse, text, pencil, highlighter, counter, blur, pixelate, spotlight, crop

    var title: String {
        switch self {
        case .select: return "Select & Move (V)"
        case .arrow: return "Arrow (A)"
        case .line: return "Line (L)"
        case .rect: return "Rectangle (R)"
        case .filledRect: return "Filled Rectangle (F)"
        case .ellipse: return "Ellipse (O)"
        case .text: return "Text (T)"
        case .pencil: return "Pencil (P)"
        case .highlighter: return "Highlighter (H)"
        case .counter: return "Counter (N)"
        case .blur: return "Blur (B)"
        case .pixelate: return "Pixelate (X)"
        case .spotlight: return "Spotlight (S)"
        case .crop: return "Crop (C)"
        }
    }

    var symbols: [String] {
        switch self {
        case .select: return ["cursorarrow"]
        case .arrow: return ["arrow.up.right"]
        case .line: return ["line.diagonal", "minus"]
        case .rect: return ["rectangle"]
        case .filledRect: return ["rectangle.fill"]
        case .ellipse: return ["circle"]
        case .text: return ["textformat", "character"]
        case .pencil: return ["pencil.tip", "pencil"]
        case .highlighter: return ["highlighter", "paintbrush.pointed", "paintbrush"]
        case .counter: return ["1.circle"]
        case .blur: return ["drop.halffull", "aqi.medium", "circle.dotted"]
        case .pixelate: return ["checkerboard.rectangle", "square.grid.3x3"]
        case .spotlight: return ["flashlight.on.fill", "light.max", "sun.max"]
        case .crop: return ["crop"]
        }
    }

    var key: Character {
        switch self {
        case .select: return "v"
        case .arrow: return "a"
        case .line: return "l"
        case .rect: return "r"
        case .filledRect: return "f"
        case .ellipse: return "o"
        case .text: return "t"
        case .pencil: return "p"
        case .highlighter: return "h"
        case .counter: return "n"
        case .blur: return "b"
        case .pixelate: return "x"
        case .spotlight: return "s"
        case .crop: return "c"
        }
    }

    var kind: AnnoKind? {
        switch self {
        case .select, .crop: return nil
        case .arrow: return .arrow
        case .line: return .line
        case .rect: return .rect
        case .filledRect: return .filledRect
        case .ellipse: return .ellipse
        case .text: return .text
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        case .counter: return .counter
        case .blur: return .blur
        case .pixelate: return .pixelate
        case .spotlight: return .spotlight
        }
    }
}

// MARK: - Annotation items

enum AnnoKind: String, Codable {
    case arrow, line, rect, filledRect, ellipse, text, pencil, highlighter, counter, blur, pixelate, spotlight, image

    var isRectLike: Bool { [.rect, .filledRect, .ellipse, .blur, .pixelate, .spotlight, .image].contains(self) }
    var usesColor: Bool { ![.blur, .pixelate, .spotlight, .image].contains(self) }
    var usesWidth: Bool { ![.text, .filledRect, .spotlight, .image].contains(self) }

    var defaultWidth: CGFloat {
        switch self {
        case .arrow: return 5
        case .highlighter: return 22
        case .counter: return 5
        case .blur, .pixelate: return 6
        default: return 4
        }
    }

    var widthRange: ClosedRange<Double> {
        switch self {
        case .highlighter: return 6...60
        case .counter: return 2...16
        case .blur, .pixelate: return 1...20
        default: return 1...30
        }
    }

    var widthLabel: String {
        switch self {
        case .counter: return "Size"
        case .blur, .pixelate: return "Intensity"
        default: return "Width"
        }
    }

    var title: String {
        switch self {
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .rect: return "Rectangle"
        case .filledRect: return "Filled Rectangle"
        case .ellipse: return "Ellipse"
        case .text: return "Text"
        case .pencil: return "Pencil"
        case .highlighter: return "Highlighter"
        case .counter: return "Counter"
        case .blur: return "Blur"
        case .pixelate: return "Pixelate"
        case .spotlight: return "Spotlight"
        case .image: return "Image"
        }
    }
}

struct AnnoItem: Codable, Equatable {
    var id: UUID = UUID()
    var kind: AnnoKind
    /// Start / end points (or rect corners). Image-point coordinates, top-left origin.
    var p1: CGPoint = .zero
    var p2: CGPoint = .zero
    /// Curved-arrow control point.
    var control: CGPoint? = nil
    /// Freehand points (pencil / highlighter).
    var points: [CGPoint] = []
    var color: String = "#FF3B30"
    var width: CGFloat = 4
    /// Arrow style (0-3), text style (0-6), blur (0 smooth / 1 secure), spotlight (0 rect / 1 ellipse).
    var style: Int = 0
    var text: String = ""
    var fontSize: CGFloat = 28
    var number: Int = 1
    var seed: UInt32 = 1
    var imageData: Data? = nil

    init(kind: AnnoKind) {
        self.kind = kind
        self.seed = UInt32.random(in: 1...UInt32.max)
    }

    var rect: CGRect { AnnoGeo.rect(p1, p2) }
    var nsColor: NSColor { NSColor(hex: color) }

    mutating func apply(_ t: CGAffineTransform) {
        p1 = p1.applying(t)
        p2 = p2.applying(t)
        control = control?.applying(t)
        points = points.map { $0.applying(t) }
    }

    mutating func translate(_ dx: CGFloat, _ dy: CGFloat) {
        apply(CGAffineTransform(translationX: dx, y: dy))
    }
}

// MARK: - Background settings

struct AnnoBackground: Codable, Equatable {
    var enabled = false
    /// Index into `AnnoFill.all`, or -1 for the custom image.
    var fillIndex = 0
    var customImage: Data? = nil
    var padding: CGFloat = 64
    var inset: CGFloat = 0
    var cornerRadius: CGFloat = 12
    var shadow: CGFloat = 0.5
    /// 0...8, row-major starting top-left. 4 = centre.
    var alignment = 4
    /// Index into `AnnoAspect.options`.
    var aspect = 0
    var autoBalance = false
    /// Built-in wallpaper index (Wallpapers.builtin). Takes precedence over `fillIndex`.
    var wallpaper: Int? = nil
    /// Plain colour (hex). Takes precedence over wallpaper / gradients.
    var plainColor: String? = nil

    /// Which kind of fill is active (for the sidebar's selection rings).
    var fillKey: String {
        if let c = plainColor { return "color:" + c.uppercased() }
        if let w = wallpaper { return "wall:\(w)" }
        return fillIndex < 0 ? "custom" : "grad:\(fillIndex)"
    }
}

enum AnnoAspect {
    static let options: [(String, CGFloat?)] = [
        ("Auto", nil), ("1:1  Square", 1), ("4:3", 4.0 / 3), ("3:2", 1.5), ("16:9  Landscape", 16.0 / 9),
        ("16:10", 1.6), ("9:16  Story", 9.0 / 16), ("3:4", 0.75), ("4:5  Portrait", 0.8), ("2:1  Banner", 2),
    ]
    static func ratio(_ i: Int) -> CGFloat? { (i >= 0 && i < options.count) ? options[i].1 : nil }

    static let cropOptions: [(String, CGFloat?)] = [
        ("Freeform", nil), ("Original", -1), ("1:1", 1), ("4:3", 4.0 / 3), ("3:2", 1.5), ("16:9", 16.0 / 9),
        ("16:10", 1.6), ("9:16", 9.0 / 16), ("3:4", 0.75), ("2:3", 2.0 / 3),
    ]
}

struct AnnoFill {
    let name: String
    let colors: [String]
    let angle: CGFloat     // degrees
    let radial: Bool
    /// Soft multi-colour blend: colours[0] base with blurred blobs of the other colours.
    var blobs: Bool = false

    /// Order shown in the Background sidebar (first 10 = collapsed view).
    static let gridOrder: [Int] = [20, 21, 22, 23, 24, 9, 1, 12, 4, 25, 26, 27, 28, 29, 2, 3, 0, 6, 7, 10, 11, 13, 14, 15, 16, 8, 5]

    static let all: [AnnoFill] = [
        AnnoFill(name: "Ember", colors: ["#FF7E5F", "#FEB47B"], angle: 35, radial: false),
        AnnoFill(name: "Tide", colors: ["#2E3192", "#1BFFFF"], angle: 45, radial: false),
        AnnoFill(name: "Plum", colors: ["#8E2DE2", "#4A00E0"], angle: 60, radial: false),
        AnnoFill(name: "Fern", colors: ["#11998E", "#38EF7D"], angle: 30, radial: false),
        AnnoFill(name: "Blush", colors: ["#FFD3A5", "#FD6585"], angle: 50, radial: false),
        AnnoFill(name: "Graphite", colors: ["#232526", "#414345"], angle: 90, radial: false),
        AnnoFill(name: "Haze", colors: ["#A1C4FD", "#C2E9FB"], angle: 20, radial: false),
        AnnoFill(name: "Blaze", colors: ["#F12711", "#F5AF19"], angle: 40, radial: false),
        AnnoFill(name: "Lagoon", colors: ["#43CEA2", "#185A9D"], angle: 70, radial: false),
        AnnoFill(name: "Candy", colors: ["#FC5C7D", "#6A82FB"], angle: 45, radial: false),
        AnnoFill(name: "Dusk", colors: ["#2C3E50", "#FD746C"], angle: 80, radial: false),
        AnnoFill(name: "Lime", colors: ["#D4FC79", "#96E6A1"], angle: 30, radial: false),
        AnnoFill(name: "Orchid", colors: ["#FA71CD", "#C471F5"], angle: 0, radial: true),
        AnnoFill(name: "Slate", colors: ["#BDC3C7", "#2C3E50"], angle: 0, radial: true),
        AnnoFill(name: "Aurora", colors: ["#00C9FF", "#92FE9D"], angle: 25, radial: false),
        AnnoFill(name: "Prism", colors: ["#FF9A8B", "#FF6A88", "#FF99AC"], angle: 55, radial: false),
        AnnoFill(name: "Citrus", colors: ["#FDC830", "#F37335"], angle: 65, radial: false),
        AnnoFill(name: "Paper", colors: ["#FFFFFF"], angle: 0, radial: false),
        AnnoFill(name: "Ink", colors: ["#1C1C1E"], angle: 0, radial: false),
        AnnoFill(name: "Indigo", colors: ["#5856D6"], angle: 0, radial: false),
        AnnoFill(name: "Nebula", colors: ["#7B5CF0", "#F28AC6", "#5AC8FA", "#C38BF5"], angle: 0, radial: false, blobs: true),
        AnnoFill(name: "Sorbet", colors: ["#FF8A80", "#FFD180", "#FF5C8A", "#FFB3C7"], angle: 0, radial: false, blobs: true),
        AnnoFill(name: "Deep Sea", colors: ["#0B1E5B", "#1E6BFF", "#00C2FF", "#2B2E83"], angle: 0, radial: false, blobs: true),
        AnnoFill(name: "Mint", colors: ["#3FD3B6", "#B6F2E0", "#2BB5C9", "#E6FFF7"], angle: 0, radial: false, blobs: true),
        AnnoFill(name: "Peach", colors: ["#FF9A76", "#FFC3A0", "#FF6F61", "#FFD3B6"], angle: 0, radial: false, blobs: true),
        AnnoFill(name: "Lilac Mist", colors: ["#B9A8F5", "#F3D5F7", "#8EC5FC", "#E0C3FC"], angle: 0, radial: false, blobs: true),
        AnnoFill(name: "Fog", colors: ["#E6E7EB", "#C9CCD6", "#F5F5F7", "#D7DBE6"], angle: 0, radial: false, blobs: true),
        AnnoFill(name: "Sky", colors: ["#3A7BFD", "#7CC4FF", "#B388FF", "#5E9BFF"], angle: 0, radial: false, blobs: true),
        AnnoFill(name: "Midnight", colors: ["#0D0A2C", "#3B1C8C", "#141E6B", "#5B2A9E"], angle: 0, radial: false, blobs: true),
        AnnoFill(name: "Sunset", colors: ["#FF3D6E", "#FFB14A", "#7A3CFF", "#FF7A45"], angle: 0, radial: false, blobs: true),
    ]

    func draw(in r: CGRect, ctx: CGContext) {
        let cols = colors.map { NSColor(hex: $0).cgColor }
        if cols.count == 1 { ctx.setFillColor(cols[0]); ctx.fill(r); return }
        if blobs {
            ctx.saveGState()
            ctx.clip(to: r)
            ctx.setFillColor(cols[0]); ctx.fill(r)
            let spots: [(CGFloat, CGFloat)] = [(0.15, 0.2), (0.85, 0.3), (0.3, 0.9), (0.9, 0.95), (0.55, 0.5)]
            let rad = max(r.width, r.height) * 0.8
            for (i, c) in colors.dropFirst().enumerated() {
                let base = NSColor(hex: c)
                guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                         colors: [base.cgColor, base.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) else { continue }
                let sp = spots[i % spots.count]
                let center = CGPoint(x: r.minX + r.width * sp.0, y: r.minY + r.height * sp.1)
                ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: rad, options: [])
            }
            ctx.restoreGState()
            return
        }
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: cols as CFArray, locations: nil) else { return }
        ctx.saveGState()
        ctx.clip(to: r)
        if radial {
            let c = CGPoint(x: r.minX + r.width * 0.3, y: r.minY + r.height * 0.25)
            ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: hypot(r.width, r.height) * 0.9,
                                   options: [.drawsAfterEndLocation])
        } else {
            let a = angle * .pi / 180
            let half = (abs(r.width * cos(a)) + abs(r.height * sin(a))) / 2
            let c = CGPoint(x: r.midX, y: r.midY)
            let d = CGPoint(x: cos(a) * half, y: sin(a) * half)
            ctx.drawLinearGradient(g, start: CGPoint(x: c.x - d.x, y: c.y - d.y), end: CGPoint(x: c.x + d.x, y: c.y + d.y),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        ctx.restoreGState()
    }

    static func thumbnail(_ index: Int, size: NSSize, customImage: Data? = nil) -> NSImage {
        NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let path = CGPath(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.addPath(path); ctx.clip()
            if index < 0, let d = customImage, let img = NSImage(data: d) {
                img.draw(in: rect)
            } else if index >= 0 && index < all.count {
                all[index].draw(in: rect, ctx: ctx)
            }
            ctx.resetClip()
            ctx.addPath(path)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.18).cgColor)
            ctx.setLineWidth(1)
            ctx.strokePath()
            return true
        }
    }
}

// MARK: - Document

struct AnnoDoc {
    var base: CGImage
    /// Size of the base image in points.
    var baseSize: CGSize
    /// Changes whenever `base` pixels change (cache key for effects).
    var baseID = UUID()
    var items: [AnnoItem] = []
    var background = AnnoBackground()

    var pixelScale: CGFloat { CGFloat(base.width) / max(1, baseSize.width) }
}

struct AnnoProjectFile: Codable {
    var format = "lenscap-annotate"
    var version = 1
    var base: Data
    var baseSize: CGSize
    var items: [AnnoItem]
    var background: AnnoBackground
    var sourcePath: String?
}

enum AnnoDefaults {
    static let bgPresetsKey = "lenscap.annotate.backgroundPresets"
    static let lastBackgroundKey = "lenscap.annotate.lastBackground"
    static let lastColorKey = "lenscap.annotate.lastColor"
    static let lastToolKey = "lenscap.annotate.lastTool"

    static var presets: [String: AnnoBackground] {
        get {
            guard let d = UserDefaults.standard.data(forKey: bgPresetsKey),
                  let p = try? JSONDecoder().decode([String: AnnoBackground].self, from: d) else { return [:] }
            return p
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: bgPresetsKey) }
    }

    static var lastBackground: AnnoBackground {
        get {
            guard let d = UserDefaults.standard.data(forKey: lastBackgroundKey),
                  var b = try? JSONDecoder().decode(AnnoBackground.self, from: d) else { return AnnoBackground() }
            b.enabled = false
            return b
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: lastBackgroundKey) }
    }

    static var favoriteColors: [String] {
        get { UserDefaults.standard.stringArray(forKey: PrefKey.colorPalette) ?? ["#FF3B30", "#FFCC00", "#34C759", "#007AFF", "#000000", "#FFFFFF"] }
        set { UserDefaults.standard.set(newValue, forKey: PrefKey.colorPalette) }
    }

    static let projectType: UTType = UTType(filenameExtension: "lenscap") ?? .json
}

enum AnnoIcons {
    static func image(_ names: [String], size: CGFloat = 15, weight: NSFont.Weight = .regular) -> NSImage {
        for n in names {
            if let img = NSImage(systemSymbolName: n, accessibilityDescription: n) {
                return img.withSymbolConfiguration(.init(pointSize: size, weight: weight)) ?? img
            }
        }
        return NSImage(size: NSSize(width: size, height: size))
    }
    static func image(_ name: String, size: CGFloat = 15) -> NSImage { image([name], size: size) }

    static func swatch(_ hex: String, size: CGFloat = 18, selected: Bool = false) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            let inner = r.insetBy(dx: 2, dy: 2)
            let p = NSBezierPath(ovalIn: inner)
            NSColor(hex: hex).setFill()
            p.fill()
            NSColor.black.withAlphaComponent(0.25).setStroke()
            p.lineWidth = 1
            p.stroke()
            if selected {
                let ring = NSBezierPath(ovalIn: r.insetBy(dx: 0.75, dy: 0.75))
                NSColor.controlAccentColor.setStroke()
                ring.lineWidth = 1.5
                ring.stroke()
            }
            return true
        }
    }
}
