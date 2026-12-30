import AppKit

/// Non-UI checks runnable with `Lenscap --selftest` (used during development).
@MainActor
enum SelfTest {
    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool) {
            print("\(pass ? "PASS" : "FAIL")  \(name)")
            if !pass { ok = false }
        }
        Prefs.registerDefaults()

        // Shortcut round-trip
        let s = Shortcut(keyCode: 18, modifiers: 4608)
        check("shortcut round-trip", Shortcut(stored: s.stored) == s)

        // Image write / read
        if let ctx = ImageUtil.context(width: 64, height: 32) {
            ctx.setFillColor(NSColor.systemRed.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
            let img = ctx.makeImage()!
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("lenscap-selftest.png")
            check("png write", Output.write(img, to: url))
            let back = NSImage(contentsOf: url)?.representations.first
            check("png read back 64x32", back?.pixelsWide == 64 && back?.pixelsHigh == 32)
            check("resize half", ImageUtil.resize(img, scale: 0.5)?.width == 32)
            try? FileManager.default.removeItem(at: url)
        }

        // Validate the extension and format tokens independently of personal filename settings.
        let a = Output.fileName(kind: .area, ext: "png")
        check("file name format", a.hasSuffix(".png") && a.count > 4)
        check("file name tokens", Output.expand(format: "Lenscap %a %%", appName: "Test") == "Lenscap Test %")

        // Scrolling stitcher
        check("scroll stitcher", ScrollStitcher.selfTest())
        return ok
    }
}

// MARK: - UI snapshot harness (`Lenscap --snapshot-ui <dir>`): opens real windows and renders them to PNGs.
@MainActor
enum UISnapshot {
    static func sampleScreenshot() -> CGImage {
        let w = 1200, h = 760
        let ctx = ImageUtil.context(width: w, height: h)!
        ctx.setFillColor(NSColor(hex: "#F4F5F7").cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(NSColor(hex: "#E2E4E9").cgColor); ctx.fill(CGRect(x: 0, y: h - 56, width: w, height: 56))
        for (i, c) in ["#FF5F57", "#FEBC2E", "#28C840"].enumerated() {
            ctx.setFillColor(NSColor(hex: c).cgColor); ctx.fillEllipse(in: CGRect(x: 22 + i * 26, y: h - 36, width: 16, height: 16))
        }
        ctx.setFillColor(NSColor(hex: "#FFFFFF").cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 260, height: h - 56))
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
        let title: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 34, weight: .bold), .foregroundColor: NSColor(hex: "#1D1D1F")]
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor(hex: "#3A3A3C")]
        NSAttributedString(string: "Quarterly Dashboard", attributes: title).draw(at: CGPoint(x: 300, y: h - 130))
        for (i, s) in ["Revenue is up 18% versus last quarter.", "Card ending 4242 · sina@example.com", "Next review: Friday 10:00 AM", "Ship the onboarding redesign"].enumerated() {
            NSAttributedString(string: s, attributes: body).draw(at: CGPoint(x: 300, y: h - 200 - i * 44))
        }
        for (i, s) in ["Inbox", "Projects", "Reports", "Settings"].enumerated() {
            NSAttributedString(string: s, attributes: body).draw(at: CGPoint(x: 32, y: h - 110 - i * 40))
        }
        NSGraphicsContext.restoreGraphicsState()
        for i in 0..<6 {
            let bh = 60 + (i * 37 % 140)
            ctx.setFillColor(NSColor(hex: "#5B5BF0").cgColor); ctx.fill(CGRect(x: 320 + i * 120, y: 40, width: 70, height: bh))
        }
        return ctx.makeImage()!
    }

    static func run(dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let img = sampleScreenshot()
        let pngURL = dir.appendingPathComponent("sample.png")
        Output.write(img, to: pngURL)

        // Annotated project with one of each common annotation + background.
        func item(_ k: AnnoKind, _ a: CGPoint, _ b: CGPoint, color: String = "#FF3B30") -> AnnoItem {
            var it = AnnoItem(kind: k); it.p1 = a; it.p2 = b; it.color = color; return it
        }
        var items: [AnnoItem] = []
        items.append(item(.rect, CGPoint(x: 290, y: 100), CGPoint(x: 700, y: 160)))
        var arrow = item(.arrow, CGPoint(x: 900, y: 330), CGPoint(x: 720, y: 230)); arrow.style = 1; items.append(arrow)
        var t = item(.text, CGPoint(x: 820, y: 340), CGPoint(x: 1120, y: 390)); t.text = "Big win!"; t.style = 2; items.append(t)
        items.append(item(.blur, CGPoint(x: 290, y: 255), CGPoint(x: 680, y: 290)))
        items.append(item(.pixelate, CGPoint(x: 290, y: 300), CGPoint(x: 600, y: 335)))
        var c1 = item(.counter, CGPoint(x: 260, y: 395), CGPoint(x: 260, y: 395), color: "#007AFF"); c1.number = 1; items.append(c1)
        var c2 = item(.counter, CGPoint(x: 260, y: 440), CGPoint(x: 260, y: 440), color: "#007AFF"); c2.number = 2; items.append(c2)
        var hl = item(.highlighter, CGPoint(x: 292, y: 412), CGPoint(x: 640, y: 412), color: "#FFCC00"); hl.width = 26
        hl.points = stride(from: 292.0, through: 640.0, by: 8).map { CGPoint(x: $0, y: 412) }; items.append(hl)
        items.append(item(.ellipse, CGPoint(x: 20, y: 70), CGPoint(x: 150, y: 120), color: "#34C759"))
        var bg = AnnoBackground(); bg.enabled = true; bg.fillIndex = 3; bg.padding = 60; bg.cornerRadius = 14
        let proj = AnnoProjectFile(base: Output.pngData(img)!, baseSize: CGSize(width: 600, height: 380), items: items.map { var i = $0; i.apply(CGAffineTransform(scaleX: 0.5, y: 0.5)); return i }, background: bg, sourcePath: nil)
        let projURL = dir.appendingPathComponent("sample.lenscap")
        try? JSONEncoder().encode(proj).write(to: projURL)
        Annotator.openProject(url: projURL)

        SettingsWindow.show()
        let item1 = CapturedItem(url: pngURL, kind: .area, savedToUserFolder: false)
        HistoryStore.shared.add(item1)
        QuickAccess.shared.show(item1)
        HistoryWindow.show()

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            MainActor.assumeIsolated {
                var n = 0
                for w in NSApp.windows where w.isVisible {
                    print("window \(w.title) frame \(w.frame)")
                    guard let view = w.contentView else { continue }
                    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    let name = (w.title.isEmpty ? String(describing: type(of: w)) : w.title).replacingOccurrences(of: "/", with: "-")
                    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("win-\(n)-\(name).png"))
                    n += 1
                }
                if let data = try? Data(contentsOf: dir.appendingPathComponent("sample.lenscap")), let f = try? JSONDecoder().decode(AnnoProjectFile.self, from: data), let cg = AnnoGeo.cgImage(from: f.base) {
                    var d = AnnoDoc(base: cg, baseSize: f.baseSize); d.items = f.items; d.background = f.background
                    if let out = AnnoRenderer.render(doc: d, cache: AnnoEffectCache()) { Output.write(out, to: dir.appendingPathComponent("export.png")) }
                }
                print("snapshots: \(n)")
                exit(0)
            }
        }
    }
}
