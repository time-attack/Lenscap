import AppKit
import UniformTypeIdentifiers

enum CaptureKind: String, Codable, CaseIterable {
    case area, window, fullscreen, scrolling, video, gif, annotated
    var isVideo: Bool { self == .video || self == .gif }
    var label: String {
        switch self {
        case .area: return "Area"
        case .window: return "Window"
        case .fullscreen: return "Fullscreen"
        case .scrolling: return "Scrolling"
        case .video: return "Video"
        case .gif: return "GIF"
        case .annotated: return "Annotated"
        }
    }
}

/// One finished capture (screenshot, recording, or exported edit). `url` always points to a real file on disk.
struct CapturedItem: Identifiable, Equatable {
    let id: UUID
    var url: URL
    var kind: CaptureKind
    var date: Date
    /// Whether `url` lives in the user's save folder (true) or only in the app's private capture folder (false).
    var savedToUserFolder: Bool

    init(url: URL, kind: CaptureKind, savedToUserFolder: Bool, date: Date = Date(), id: UUID = UUID()) {
        self.id = id; self.url = url; self.kind = kind; self.date = date; self.savedToUserFolder = savedToUserFolder
    }

    var image: NSImage? { kind.isVideo && kind != .gif ? nil : NSImage(contentsOf: url) }
    static func == (a: CapturedItem, b: CapturedItem) -> Bool { a.id == b.id }
}

/// Cross-module wiring. Every feature module depends only on Core; the App target assigns these closures at launch.
@MainActor
enum Hub {
    /// Open the annotation editor. `sourceURL` is the file the image came from (to overwrite / name exports).
    static var annotate: (_ image: NSImage, _ sourceURL: URL?) -> Void = { _, _ in }
    /// Open an editable project file (.lenscap).
    static var openProject: (_ url: URL) -> Void = { _ in }
    /// Pin an image as an always-on-top floating window.
    static var pin: (_ image: NSImage) -> Void = { _ in }
    /// Open the video trim/export editor.
    static var editVideo: (_ url: URL) -> Void = { _ in }
    /// Record a capture in history.
    static var addHistory: (_ item: CapturedItem) -> Void = { _ in }
    /// Show the quick access overlay for a capture.
    static var showQuickAccess: (_ item: CapturedItem) -> Void = { _ in }
    /// Run OCR (+QR detection) on an image and copy the text.
    static var recognizeText: (_ image: CGImage) -> Void = { _ in }
    /// Desktop icon hiding (implemented in App).
    static var setDesktopIconsHidden: (_ hidden: Bool) -> Void = { _ in }
    static var desktopIconsHidden: () -> Bool = { false }

    // MARK: Delivery

    /// Standard post-capture pipeline for still images. Honors the After Capture matrix (or `CaptureContext.override`),
    /// sRGB / border / background preset processing, file naming, clipboard mode, sound, history, upload.
    @discardableResult
    static func deliver(image: CGImage, kind: CaptureKind, scale: CGFloat = 2) -> CapturedItem? {
        let after = CaptureContext.override ?? .screenshotPrefs
        let skipBackground = CaptureContext.skipBackground || NSEvent.modifierFlags.contains(.shift)
        defer { CaptureContext.reset() }
        var img = image
        if Prefs.bool(PrefKey.convertToSRGB), let c = ImageUtil.toSRGB(img) { img = c }
        var outScale = scale
        if Prefs.bool(PrefKey.retinaDownscale), scale > 1, let s = ImageUtil.resize(img, scale: 1 / scale) { img = s; outScale = 1 }
        let preset = Prefs.string(PrefKey.backgroundPreset)
        if !skipBackground, !preset.isEmpty, kind != .annotated, let p = applyBackgroundPreset(img, outScale, preset) { img = p }
        if Prefs.bool(PrefKey.addBorder), let b = ImageUtil.addBorder(img) { img = b }

        // Always write a real file (drag & drop / history need one); it lives in the private cache unless saving.
        var customName: String? = nil
        if Prefs.bool(PrefKey.askForName) {
            guard let n = Output.askForName(default: (Output.fileName(kind: kind, ext: Prefs.imageExtension) as NSString).deletingPathExtension) else {
                return nil
            }
            customName = n
        }
        let url = Output.newURL(kind: kind, ext: Prefs.imageExtension, inUserFolder: after.save, customName: customName,
                                retina: outScale > 1)
        guard Output.write(img, to: url) else { HUD.show("Couldn't save capture", symbol: "exclamationmark.triangle"); return nil }
        let item = CapturedItem(url: url, kind: kind, savedToUserFolder: after.save)
        if Prefs.bool(PrefKey.playSound) { Sound.shutter() }
        if after.copy { Output.copy(image: img, fileURL: url) }
        addHistory(item)
        let nsImage = NSImage(cgImage: img, size: NSSize(width: CGFloat(img.width) / outScale, height: CGFloat(img.height) / outScale))
        if after.openEditor { annotate(nsImage, url) }
        if after.pin { pin(nsImage) }
        if after.upload { upload(url, nil) }
        if after.showQuickAccess { showQuickAccess(item) }
        else if after.copy { HUD.show("Copied to clipboard", symbol: "doc.on.clipboard") }
        else if after.save { HUD.show("Saved to \(url.deletingLastPathComponent().lastPathComponent)", symbol: "checkmark.circle") }
        return item
    }

    /// Post-recording pipeline. `url` is the finished file (any location); it is moved into place together with its
    /// cursor-track sidecar.
    @discardableResult
    static func deliver(fileAt url: URL, kind: CaptureKind) -> CapturedItem? {
        let after = CaptureContext.override ?? .recordingPrefs
        defer { CaptureContext.reset() }
        var customName: String? = nil
        if Prefs.bool(PrefKey.askForName) {
            customName = Output.askForName(default: (Output.fileName(kind: kind, ext: url.pathExtension) as NSString).deletingPathExtension)
        }
        let dest = Output.newURL(kind: kind, ext: url.pathExtension, inUserFolder: after.save, customName: customName)
        do {
            if url != dest {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: url, to: dest)
                CursorTrack.move(from: url, to: dest)
            }
        } catch { HUD.show("Couldn't save recording", symbol: "exclamationmark.triangle"); return nil }
        let item = CapturedItem(url: dest, kind: kind, savedToUserFolder: after.save)
        if after.copy { Output.copyFile(dest) }
        addHistory(item)
        if kind == .video, after.openEditor { editVideo(dest) }
        if after.upload { upload(dest, nil) }
        if after.showQuickAccess { showQuickAccess(item) }
        else { HUD.show("Recording saved", symbol: "checkmark.circle") }
        return item
    }
}

/// What happens after a capture (Settings → General → After Capture).
struct AfterCapture: Equatable {
    var showQuickAccess = false
    var copy = false
    var save = false
    var upload = false
    var openEditor = false
    var pin = false

    static var screenshotPrefs: AfterCapture {
        AfterCapture(showQuickAccess: Prefs.bool(PrefKey.afterShowQuickAccess), copy: Prefs.bool(PrefKey.afterCopy),
                     save: Prefs.bool(PrefKey.afterSave), upload: Prefs.bool(PrefKey.afterUpload),
                     openEditor: Prefs.bool(PrefKey.afterOpenEditor), pin: Prefs.bool(PrefKey.afterPin))
    }
    static var recordingPrefs: AfterCapture {
        AfterCapture(showQuickAccess: Prefs.bool(PrefKey.afterRecShowQuickAccess), copy: Prefs.bool(PrefKey.afterRecCopy),
                     save: Prefs.bool(PrefKey.afterRecSave), upload: Prefs.bool(PrefKey.afterRecUpload),
                     openEditor: Prefs.bool(PrefKey.recOpenEditorAfter), pin: false)
    }
    static let copyOnly = AfterCapture(copy: true)
    static let saveOnly = AfterCapture(save: true)
    static let annotateOnly = AfterCapture(openEditor: true)
    static let pinOnly = AfterCapture(pin: true)
    static let uploadOnly = AfterCapture(upload: true)

    /// URL-scheme `action=` values.
    init?(action: String) {
        switch action.lowercased() {
        case "copy": self = .copyOnly
        case "save": self = .saveOnly
        case "annotate": self = .annotateOnly
        case "pin": self = .pinOnly
        case "upload": self = .uploadOnly
        default: return nil
        }
    }
    init(showQuickAccess: Bool = false, copy: Bool = false, save: Bool = false, upload: Bool = false, openEditor: Bool = false, pin: Bool = false) {
        self.showQuickAccess = showQuickAccess; self.copy = copy; self.save = save; self.upload = upload
        self.openEditor = openEditor; self.pin = pin
    }
}

/// Per-capture context consumed (and reset) by the next `Hub.deliver` call.
@MainActor
enum CaptureContext {
    static var override: AfterCapture?
    static var skipBackground = false
    static var windowTitle: String?
    static var appName: String?
    static func reset() { override = nil; skipBackground = false; windowTitle = nil; appName = nil }
}

// MARK: - Files & clipboard

enum Output {
    static var appSupport: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Lenscap", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    /// Private folder used when "save to disk" is off (files still need to exist for drag & drop / history).
    static var captureCache: URL {
        let u = appSupport.appendingPathComponent("Captures", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func fileName(kind: CaptureKind, ext: String, date: Date = Date()) -> String {
        baseName(date: date) + "." + ext
    }

    /// Expand the file-name format (Settings → Advanced → File name format).
    /// Tokens: %y year, %m month, %n month name, %d day, %w weekday, %t window title, %a app name, %H hour, %M minute,
    /// %S second, %p AM/PM, %r random characters, %i auto-increment.
    @MainActor static func expand(format: String, date: Date = Date(), windowTitle: String? = nil, appName: String? = nil) -> String {
        let utc = Prefs.bool(PrefKey.fileNameUTC)
        func f(_ pattern: String) -> String {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            if utc { df.timeZone = TimeZone(identifier: "UTC") }
            df.dateFormat = pattern
            return df.string(from: date)
        }
        let random = String((0..<6).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
        let map: [Character: String] = [
            "y": f("yyyy"), "m": f("MM"), "n": f("MMMM"), "d": f("dd"), "w": f("EEEE"),
            "t": windowTitle ?? CaptureContext.windowTitle ?? "", "a": appName ?? CaptureContext.appName ?? "",
            "H": f("HH"), "M": f("mm"), "S": f("ss"), "p": f("a"), "r": random,
            "i": "\(max(1, Prefs.int(PrefKey.fileNameCounter)))", "%": "%",
        ]
        var out = ""
        var it = format.makeIterator()
        while let c = it.next() {
            if c == "%", let n = it.next() { out += map[n] ?? "%\(n)" } else { out.append(c) }
        }
        out = out.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        if Prefs.bool(PrefKey.fileNameRemoveIllegal) {
            let bad = CharacterSet(charactersIn: "\\?*|\"<>").union(.controlCharacters).union(.newlines)
            out = String(out.unicodeScalars.filter { !bad.contains($0) })
        }
        out = out.trimmingCharacters(in: .whitespaces)
        if out.hasPrefix(".") { out = "_" + out }
        return out.isEmpty ? "Lenscap" : String(out.prefix(200))
    }

    static func baseName(date: Date = Date()) -> String {
        MainActor.assumeIsolated {
            var fmt = Prefs.string(PrefKey.fileNameFormat)
            if fmt.isEmpty { fmt = "Lenscap %y-%m-%d at %H.%M.%S" }
            return expand(format: fmt, date: date)
        }
    }

    static func newURL(kind: CaptureKind, ext: String, inUserFolder: Bool) -> URL {
        newURL(kind: kind, ext: ext, inUserFolder: inUserFolder, customName: nil, retina: false)
    }

    static func newURL(kind: CaptureKind, ext: String, inUserFolder: Bool, customName: String?, retina: Bool = false) -> URL {
        let dir = inUserFolder ? Prefs.saveDirectory : captureCache
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let usesCounter = customName == nil && Prefs.string(PrefKey.fileNameFormat).contains("%i")
        var base = customName ?? baseName()
        if usesCounter { Prefs.set(max(1, Prefs.int(PrefKey.fileNameCounter)) + 1, PrefKey.fileNameCounter) }
        let suffix = (retina && !kind.isVideo && Prefs.bool(PrefKey.retinaSuffix)) ? "@2x" : ""
        base = base.replacingOccurrences(of: "/", with: "-")
        var url = dir.appendingPathComponent(base + suffix + "." + ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) (\(n))\(suffix).\(ext)")
            n += 1
        }
        return url
    }

    /// "Ask for name after every capture". Returns nil when cancelled.
    @MainActor static func askForName(default def: String) -> String? {
        let alert = NSAlert()
        alert.messageText = "Name this capture"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: def)
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let v = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? def : v
    }

    @discardableResult
    static func write(_ image: CGImage, to url: URL, format: String? = nil) -> Bool {
        let ext = (format ?? url.pathExtension).lowercased()
        let type: UTType = (ext == "jpg" || ext == "jpeg") ? .jpeg : (ext == "tiff" ? .tiff : .png)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return false }
        var props: [CFString: Any] = [:]
        if type == .jpeg { props[kCGImageDestinationLossyCompressionQuality] = Prefs.double(PrefKey.jpegQuality) }
        // Tag DPI so retina captures open at their point size.
        props[kCGImagePropertyDPIWidth] = 144
        props[kCGImagePropertyDPIHeight] = 144
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Honors Settings → Advanced → Clipboard ("fileAndImage" | "file" | "image").
    static func copy(image: CGImage, fileURL: URL? = nil) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let mode = Prefs.string(PrefKey.clipboardMode)
        if mode == "file", let fileURL { pb.writeObjects([fileURL as NSURL]); return }
        let ns = NSImage(cgImage: image, size: .zero)
        var objs: [NSPasteboardWriting] = [ns]
        if let fileURL, mode != "image" { objs.append(fileURL as NSURL) }
        pb.writeObjects(objs)
        if let png = pngData(image) { pb.setData(png, forType: .png) }
    }

    static func copy(nsImage: NSImage) {
        if let cg = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) { copy(image: cg) }
    }

    static func copyFile(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
    }

    static func copyText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    /// Ask the user where to save a copy of `url`.
    static func saveAs(_ url: URL, suggestedName: String? = nil) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName ?? url.lastPathComponent
        panel.directoryURL = Prefs.saveDirectory
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: url, to: dest)
        }
    }

    /// Copy a cached capture into the user's save folder. Returns the new URL.
    static func saveToUserFolder(_ item: CapturedItem) -> URL? {
        if item.savedToUserFolder { return item.url }
        let dest = newURL(kind: item.kind, ext: item.url.pathExtension, inUserFolder: true)
        do { try FileManager.default.copyItem(at: item.url, to: dest); return dest } catch { return nil }
    }
}

enum Sound {
    static let systemDir = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"
    static let shutterChoices = ["Screen Capture", "Grab", "Shutter", "Tink", "Pop", "Glass"]
    static func shutter() {
        let choice = UserDefaults.standard.string(forKey: PrefKey.shutterSound) ?? "Screen Capture"
        let file: String? = ["Screen Capture": "Screen Capture.aif", "Grab": "Grab.aif", "Shutter": "Shutter.aif"][choice]
        let s = file.flatMap { NSSound(contentsOfFile: systemDir + $0, byReference: true) } ?? NSSound(named: choice)
            ?? NSSound(contentsOfFile: systemDir + "Screen Capture.aif", byReference: true)
        s?.play()
    }
    static func beginRecord() {
        NSSound(contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/begin_record.caf", byReference: true)?.play()
    }
    static func endRecord() {
        NSSound(contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/end_record.caf", byReference: true)?.play()
    }
}

// MARK: - Image helpers

enum ImageUtil {
    static func resize(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let w = max(1, Int(CGFloat(image.width) * scale)), h = max(1, Int(CGFloat(image.height) * scale))
        return resize(image, width: w, height: h)
    }

    static func resize(_ image: CGImage, width w: Int, height h: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// Create a bitmap context (top-left origin flipped not applied; standard CG bottom-left).
    static func context(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func cgImage(_ ns: NSImage) -> CGImage? {
        ns.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// Current desktop wallpaper for a screen as a CGImage (may be nil for dynamic/unsupported wallpapers).
    static func wallpaper(for screen: NSScreen) -> CGImage? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { return nil }
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) { return img }
        return NSImage(contentsOf: url).flatMap { cgImage($0) }
    }

    static func toSRGB(_ image: CGImage) -> CGImage? {
        image.copy(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) ?? {
            guard let ctx = context(width: image.width, height: image.height) else { return nil }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return ctx.makeImage()
        }()
    }

    /// 1px (device pixel) hairline border around the image.
    static func addBorder(_ image: CGImage, color: CGColor = CGColor(gray: 0, alpha: 0.18)) -> CGImage? {
        guard let ctx = context(width: image.width, height: image.height) else { return nil }
        let r = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.draw(image, in: r)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1)
        ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
        return ctx.makeImage()
    }

    /// Place a (window) image on a padded background: wallpaper, solid colour, or nothing.
    /// `scale` is pixels per point of `image`.
    @MainActor static func windowComposite(_ image: CGImage, scale: CGFloat, screen: NSScreen?) -> CGImage {
        let mode = Prefs.int(PrefKey.windowBackground)
        guard mode != 0 else { return image }
        let pad = Int(Prefs.double(PrefKey.windowPadding) * scale)
        let w = image.width + pad * 2, h = image.height + pad * 2
        guard let ctx = context(width: w, height: h) else { return image }
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        if mode == 1, let s = screen ?? NSScreen.main, let wp = Hub.wallpaperImage(s) {
            // aspect-fill
            let iw = CGFloat(wp.width), ih = CGFloat(wp.height)
            let k = max(CGFloat(w) / iw, CGFloat(h) / ih)
            let dw = iw * k, dh = ih * k
            ctx.draw(wp, in: CGRect(x: (CGFloat(w) - dw) / 2, y: (CGFloat(h) - dh) / 2, width: dw, height: dh))
        } else {
            ctx.setFillColor(NSColor(hex: Prefs.string(PrefKey.windowBackgroundColor)).cgColor)
            ctx.fill(full)
        }
        ctx.draw(image, in: CGRect(x: pad, y: pad, width: image.width, height: image.height))
        return ctx.makeImage() ?? image
    }
}

// MARK: - HUD toast

@MainActor
enum HUD {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(_ text: String, symbol: String = "checkmark.circle", duration: TimeInterval = 1.6) {
        hideWork?.cancel()
        panel?.orderOut(nil)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .white
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .white
        icon.symbolConfiguration = .init(pointSize: 16, weight: .semibold)
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 18, bottom: 12, right: 20)
        let size = stack.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .hudWindow
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.wantsLayer = true
        bg.layer?.cornerRadius = size.height / 2
        bg.layer?.masksToBounds = true
        bg.appearance = NSAppearance(named: .vibrantDark)
        stack.frame = bg.bounds
        bg.addSubview(stack)
        p.contentView = bg
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        p.setFrameOrigin(NSPoint(x: vf.midX - size.width / 2, y: vf.minY + 80))
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
        panel = p
        let work = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 }, completionHandler: {
                MainActor.assumeIsolated { p.orderOut(nil); if panel === p { panel = nil } }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}

// MARK: - Screen geometry helpers

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
    static func screen(for displayID: CGDirectDisplayID) -> NSScreen? { screens.first { $0.displayID == displayID } }
    static var underMouse: NSScreen { screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? main! }
}

enum Geometry {
    /// Height of the primary display, used to flip between Cocoa (bottom-left) and CG/SCK (top-left) global coordinates.
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
    /// Cocoa global rect -> CG global rect (top-left origin).
    static func cgRect(fromCocoa r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
    /// CG global rect (top-left origin) -> Cocoa global rect.
    static func cocoaRect(fromCG r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
}
