import AppKit

/// Runs each capture mode and hands results to the delivery pipeline.
@MainActor
enum CaptureController {
    static func perform(_ action: AppAction) {
        if SelectionOverlay.isActive { SelectionOverlay.cancelActive(); return }
        switch action {
        // General
        case .allInOne: allInOne()
        case .toggleDesktopIcons: setDesktopIcons(hidden: !DesktopIcons.shared.hidden)
        case .openHistory: HistoryWindow.show()
        case .restoreQuickAccess: QuickAccess.shared.restoreLast()
        case .hideOverlays: QuickAccess.shared.setHidden(!QuickAccess.shared.hiddenTemporarily)
        case .openSettings: Hub.openSettings(nil)
        // Screenshots
        case .captureArea: area()
        case .capturePreviousArea: previousArea()
        case .captureFullscreen: fullscreen()
        case .captureWindow: window()
        case .timerCapture: timer()
        case .scrollingCapture: ScrollingCapture.shared.start()
        case .captureText: TextRecognizer.captureText()
        case .captureAreaCopy: area(after: .copyOnly)
        case .captureAreaSave: area(after: .saveOnly)
        case .captureAreaAnnotate: area(after: .annotateOnly)
        case .captureAreaPin: area(after: .pinOnly)
        case .captureAreaUpload: area(after: .uploadOnly)
        case .captureFullscreenCopy: fullscreen(after: .copyOnly)
        case .captureWindowCopy: window(after: .copyOnly)
        // Recording
        case .recordVideo: record(.video)
        case .recordGIF: record(.gif)
        case .recordStudio: record(.studio)
        // Other
        case .openAnnotate: openAnnotate()
        case .annotateClipboard:
            if let img = clipboardImage() { Hub.annotate(img, nil) } else { HUD.show("No image on the clipboard", symbol: "doc.on.clipboard") }
        case .pinClipboard:
            if let img = clipboardImage() { Hub.pin(img) } else { HUD.show("No image on the clipboard", symbol: "doc.on.clipboard") }
        case .pinFile: pinFile()
        case .closeAllPins: PinManager.closeAll()
        }
    }

    static func setDesktopIcons(hidden h: Bool) {
        DesktopIcons.shared.setHidden(h)
        Prefs.set(h, PrefKey.hideDesktopIcons)
        HUD.show(h ? "Desktop icons hidden" : "Desktop icons visible", symbol: h ? "eye.slash" : "eye")
    }

    static func clipboardImage() -> NSImage? {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingContentsConformToTypes: ["public.image"]]) as? [URL],
           let u = urls.first, let img = NSImage(contentsOf: u) { return img }
        return NSImage(pasteboard: pb)
    }

    static func record(_ f: RecordingFormat) {
        if RecordingController.shared.isRecording { RecordingController.shared.stop() }
        else { RecordingSetup.present(format: f) }
    }

    static func openAnnotate() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image, .init(filenameExtension: "lenscap") ?? .data]
        p.allowsMultipleSelection = true
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK else { return }
        for u in p.urls {
            if u.pathExtension.lowercased() == "lenscap" { Hub.openProject(u) }
            else if let img = NSImage(contentsOf: u) { Hub.annotate(img, u) }
        }
    }

    static func pinFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.allowsMultipleSelection = true
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK else { return }
        for u in p.urls { if let img = NSImage(contentsOf: u) { Hub.pin(img) } }
    }

    // MARK: modes

    static func area(after: AfterCapture? = nil) {
        CaptureIcons.begin()
        SelectionOverlay.begin(SelectionOptions(mode: .areaOrWindow)) { r in
            guard let r else { CaptureIcons.end(); return }
            Task { await still(r, after: after) }
        }
    }

    static func window(after: AfterCapture? = nil) {
        var o = SelectionOptions(mode: .window)
        o.freeze = false
        o.hint = "Click a window · Hold ⇧ for a transparent background · Esc to cancel"
        SelectionOverlay.begin(o) { r in
            guard let r else { return }
            Task { await still(r, after: after) }
        }
    }

    static func fullscreen(screen: NSScreen = NSScreen.underMouse, after: AfterCapture? = nil) {
        guard ScreenCapturer.hasPermission else { _ = ScreenCapturer.requestPermission(); permissionHUD(); return }
        CaptureIcons.begin()
        Task {
            defer { CaptureIcons.end() }
            do {
                let img = try await ScreenCapturer.capture(displayID: screen.displayID, showCursor: Prefs.bool(PrefKey.showCursor))
                CaptureContext.override = after
                CaptureContext.appName = NSWorkspace.shared.frontmostApplication?.localizedName
                Hub.deliver(image: img, kind: .fullscreen, scale: CGFloat(img.width) / screen.frame.width)
            } catch { HUD.show("Capture failed: \(error.localizedDescription)", symbol: "exclamationmark.triangle") }
        }
    }

    /// Capture a rect given in Cocoa global coordinates without any UI (previous area, URL scheme).
    static func captureRect(_ rect: CGRect, after: AfterCapture? = nil) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) else { HUD.show("Area is off-screen", symbol: "exclamationmark.triangle"); return }
        guard ScreenCapturer.hasPermission else { _ = ScreenCapturer.requestPermission(); permissionHUD(); return }
        let r = rect.intersection(screen.frame)
        let local = r.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        let displayRect = CGRect(x: local.minX, y: screen.frame.height - local.maxY, width: local.width, height: local.height)
        CaptureIcons.begin()
        Task {
            defer { CaptureIcons.end() }
            do {
                let img = try await ScreenCapturer.capture(displayID: screen.displayID, rect: displayRect, showCursor: Prefs.bool(PrefKey.showCursor))
                CaptureContext.override = after
                Hub.deliver(image: img, kind: .area, scale: CGFloat(img.width) / max(displayRect.width, 1))
            } catch { HUD.show("Capture failed", symbol: "exclamationmark.triangle") }
        }
    }

    static func previousArea(after: AfterCapture? = nil) {
        guard let rect = Prefs.lastAreaRect, NSScreen.screens.contains(where: { $0.frame.intersects(rect) }) else { area(after: after); return }
        captureRect(rect, after: after)
    }

    static func timer() {
        var o = SelectionOptions(mode: .areaOrWindow)
        o.freeze = false
        o.hint = "Select what to capture in \(Prefs.int(PrefKey.timerSeconds))s · Return for fullscreen"
        o.adjustable = true
        o.actions = [SelectionAction("capture", "Start Timer", "timer")]
        SelectionOverlay.begin(o) { r in
            guard let r else { return }
            runTimer(r)
        }
    }

    static func runTimer(_ r: SelectionResult) {
        Countdown.run(max(1, Prefs.int(PrefKey.timerSeconds)), on: r.screen) {
            CaptureIcons.begin()
            Task {
                let fresh = SelectionResult(screen: r.screen, rect: r.rect, windowID: r.windowID, frozenImage: nil,
                                            scale: r.scale, frozen: false, action: nil, transparent: r.transparent)
                await still(fresh, after: nil)
            }
        }
    }

    static func allInOne() {
        var o = SelectionOptions(mode: .areaOrWindow)
        o.adjustable = true
        if Prefs.bool(PrefKey.allInOneRememberSelection) { o.initialRect = Prefs.lastAreaRect }
        o.hint = "Drag to select · Space for window · Return to capture"
        o.actions = [SelectionAction("area", "Capture", "camera")]
        o.accessory = { AllInOneBar(overlay: $0) }
        CaptureIcons.begin()
        SelectionOverlay.begin(o) { r in
            guard let r else { CaptureIcons.end(); return }
            if r.windowID == nil, r.rect.size != r.screen.frame.size { Prefs.lastAreaRect = r.rect }
            switch r.action {
            case "recording":
                CaptureIcons.end()
                RecordingSetup.present(format: .video, initialRect: r.rect)
            case "scrolling":
                CaptureIcons.end()
                ScrollingCapture.shared.start(selection: r)
            case "timer":
                CaptureIcons.end()
                runTimer(r)
            case "ocr":
                Task { defer { CaptureIcons.end() }; if let (img, _) = await r.captureStill() { Hub.recognizeText(img) } }
            case "pin":
                Task {
                    defer { CaptureIcons.end() }
                    if let (img, _) = await r.captureStill() {
                        Hub.pin(NSImage(cgImage: img, size: NSSize(width: CGFloat(img.width) / r.scale, height: CGFloat(img.height) / r.scale)))
                    }
                }
            default: Task { await still(r, after: nil) }
            }
        }
    }

    static func still(_ r: SelectionResult, after: AfterCapture?) async {
        defer { CaptureIcons.end() }
        guard let (img, kind) = await r.captureStill() else { HUD.show("Capture failed", symbol: "exclamationmark.triangle"); return }
        let scale: CGFloat = r.windowID != nil ? r.screen.backingScaleFactor : r.scale
        let isFull = r.windowID == nil && r.rect.size == r.screen.frame.size
        if r.transparent { CaptureContext.skipBackground = true }
        CaptureContext.override = after
        Hub.deliver(image: img, kind: isFull ? .fullscreen : kind, scale: scale)
    }

    static func permissionHUD() {
        HUD.show("Allow Screen Recording for Lenscap in System Settings", symbol: "lock.shield", duration: 3)
    }
}

/// "Hide desktop icons while capturing": excludes Finder's icon layer from captures for the duration of a capture flow.
@MainActor
enum CaptureIcons {
    private static var depth = 0
    private static var previous = false
    static func begin() {
        guard Prefs.bool(PrefKey.hideIconsWhileCapturing) else { return }
        if depth == 0 { previous = Prefs.bool(PrefKey.hideIconsInScreenshots); Prefs.set(true, PrefKey.hideIconsInScreenshots) }
        depth += 1
    }
    static func end() {
        guard depth > 0 else { return }
        depth -= 1
        if depth == 0 { Prefs.set(previous, PrefKey.hideIconsInScreenshots) }
    }
}

// MARK: - HUD building blocks shared by the All-In-One bar and the recording panel

/// Text cell that centres its single line vertically.
final class HUDCenteredCell: NSTextFieldCell {
    private func centered(_ r: NSRect) -> NSRect {
        let h = cellSize(forBounds: r).height
        return NSRect(x: r.minX, y: r.minY + max(0, (r.height - h) / 2), width: r.width, height: h)
    }
    override func drawingRect(forBounds rect: NSRect) -> NSRect { centered(super.drawingRect(forBounds: rect)) }
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: centered(rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: centered(rect), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

/// Small dark numeric field used for W × H.
final class HUDNumberField: NSTextField {
    override class var cellClass: AnyClass? { get { HUDCenteredCell.self } set {} }
    init(width: CGFloat = 58) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 28))
        isBezeled = false
        drawsBackground = false
        textColor = .white
        font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        alignment = .center
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        cell?.usesSingleLineMode = true
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Plain icon button for HUDs (optionally a toggle that lights up when on).
final class HUDIconButton: NSButton {
    var isOn = false { didSet { needsDisplay = true } }
    var isToggle = false
    var symbolName: String { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    let side: CGFloat

    init(symbol: String, tip: String, side: CGFloat = 36, target: AnyObject?, action: Selector?) {
        symbolName = symbol
        self.side = side
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        self.target = target
        self.action = action
        isBordered = false
        title = ""
        toolTip = tip
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: side, height: side) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 2, dy: 2)
        if isToggle && isOn {
            Theme.accent.setFill()
            NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
        } else if hovering {
            Theme.hudHover.setFill()
            NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
        }
        guard let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(.init(pointSize: side * 0.42, weight: .regular)) else { return }
        let color: NSColor = (isToggle && !isOn) ? NSColor.white.withAlphaComponent(0.75) : .white
        let tinted = NSImage(size: img.size, flipped: false) { rr in img.draw(in: rr); color.set(); rr.fill(using: .sourceAtop); return true }
        let s = tinted.size
        tinted.draw(in: NSRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height))
    }
}

/// Large "Record Video   ↩" style row.
final class HUDRowButton: NSButton {
    private var hovering = false { didSet { needsDisplay = true } }
    let symbol: String
    var label: String { didSet { needsDisplay = true } }
    var hint: String { didSet { needsDisplay = true } }

    init(symbol: String, label: String, hint: String, target: AnyObject?, action: Selector?) {
        self.symbol = symbol; self.label = label; self.hint = hint
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 48))
        self.target = target
        self.action = action
        isBordered = false
        title = ""
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        if hovering {
            Theme.hudHover.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 4), xRadius: 9, yRadius: 9).fill()
        }
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(.init(pointSize: 17, weight: .medium)) {
            let tinted = NSImage(size: img.size, flipped: false) { r in img.draw(in: r); NSColor.white.set(); r.fill(using: .sourceAtop); return true }
            let s = tinted.size
            tinted.draw(in: NSRect(x: 18 + (26 - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height))
        }
        let t = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 16, weight: .medium), .foregroundColor: NSColor.white])
        t.draw(at: NSPoint(x: 58, y: (bounds.height - t.size().height) / 2))
        let h = NSAttributedString(string: hint, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .regular), .foregroundColor: Theme.hudSecondary])
        h.draw(at: NSPoint(x: bounds.width - h.size().width - 20, y: (bounds.height - h.size().height) / 2))
    }
}

/// W × H fields + presets pull-down, bound to a live selection overlay.
final class HUDSizeGroup: NSStackView, NSTextFieldDelegate {
    weak var overlay: SelectionOverlay?
    let wField = HUDNumberField()
    let hField = HUDNumberField()
    private let presetsMenu = NSMenu()

    static let ratios: [(String, CGFloat?)] = [("Freeform", nil), ("1:1  Square", 1), ("4:3", 4.0 / 3), ("3:2", 1.5), ("16:9", 16.0 / 9),
                                               ("16:10", 1.6), ("9:16  Vertical", 9.0 / 16), ("4:5  Portrait", 0.8)]
    static let sizes: [CGSize] = [CGSize(width: 640, height: 480), CGSize(width: 800, height: 600), CGSize(width: 1080, height: 1080),
                                  CGSize(width: 1280, height: 720), CGSize(width: 1440, height: 900), CGSize(width: 1920, height: 1080)]

    init(overlay: SelectionOverlay, showFit: Bool) {
        self.overlay = overlay
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 6
        alignment = .centerY
        let x = NSTextField(labelWithString: "×")
        x.textColor = Theme.hudSecondary
        x.font = .systemFont(ofSize: 14)
        for f in [wField, hField] { f.delegate = self; f.target = self; f.action = #selector(commit) }
        var views: [NSView] = [wField, x, hField]
        if showFit {
            views.append(HUDIconButton(symbol: "arrow.up.left.and.arrow.down.right", tip: "Fit to screen", side: 32, target: self, action: #selector(fitTapped)))
        }
        let ratioHeader = NSMenuItem(title: "Aspect Ratio", action: nil, keyEquivalent: ""); ratioHeader.isEnabled = false
        presetsMenu.addItem(ratioHeader)
        for (i, r) in Self.ratios.enumerated() {
            let it = NSMenuItem(title: r.0, action: #selector(ratioPicked(_:)), keyEquivalent: "")
            it.target = self; it.tag = i
            presetsMenu.addItem(it)
        }
        presetsMenu.addItem(.separator())
        let sizeHeader = NSMenuItem(title: "Size", action: nil, keyEquivalent: ""); sizeHeader.isEnabled = false
        presetsMenu.addItem(sizeHeader)
        for (i, s) in Self.sizes.enumerated() {
            let it = NSMenuItem(title: "\(Int(s.width)) × \(Int(s.height))", action: #selector(sizePicked(_:)), keyEquivalent: "")
            it.target = self; it.tag = i
            presetsMenu.addItem(it)
        }
        let presetsButton = HUDIconButton(symbol: "crop", tip: "Aspect ratio & size presets", side: 32, target: self, action: #selector(showPresets(_:)))
        views.append(presetsButton)
        setViews(views, in: .leading)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(from o: SelectionOverlay) {
        let s = o.selection?.size ?? o.activeScreen.frame.size
        if wField.currentEditor() == nil { wField.stringValue = "\(Int(s.width))" }
        if hField.currentEditor() == nil { hField.stringValue = "\(Int(s.height))" }
        for it in presetsMenu.items where it.action == #selector(ratioPicked(_:)) {
            it.state = (Self.ratios[it.tag].1 == o.aspectRatio) ? .on : .off
        }
    }

    @objc private func commit() {
        guard let o = overlay else { return }
        let w = Double(wField.stringValue).map { CGFloat($0) } ?? 0
        let h = Double(hField.stringValue).map { CGFloat($0) } ?? 0
        if o.selection == nil, w > 1, h > 1 { o.applyFixedSize(CGSize(width: w, height: h)) }
        else { o.setSize(width: w > 1 ? w : nil, height: h > 1 ? h : nil) }
        window?.makeFirstResponder(nil)
        o.refocus()
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) { window?.makeFirstResponder(nil); overlay?.refocus(); return true }
        if sel == #selector(NSResponder.insertTab(_:)) { window?.makeFirstResponder(control === wField ? hField : wField); return true }
        return false
    }
    @objc private func showPresets(_ b: NSButton) {
        presetsMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }
    @objc private func ratioPicked(_ i: NSMenuItem) { overlay?.applyAspect(Self.ratios[i.tag].1); overlay?.refocus() }
    @objc private func sizePicked(_ i: NSMenuItem) { overlay?.aspectRatio = nil; overlay?.applyFixedSize(Self.sizes[i.tag]); overlay?.refocus() }
    @objc private func fitTapped() { guard let o = overlay else { return }; o.aspectRatio = nil; o.applyFixedSize(o.activeScreen.frame.size) }
}

/// Shared drop shadow for floating HUD groups.
@MainActor func hudGroupShadow() -> NSShadow {
    let s = NSShadow()
    s.shadowBlurRadius = 18
    s.shadowOffset = NSSize(width: 0, height: -6)
    s.shadowColor = NSColor.black.withAlphaComponent(0.45)
    return s
}

// MARK: - All-In-One bar

/// [Area | Fullscreen | Window | Scrolling | Timer | OCR | Recording]  [W × H  ⌗]
@MainActor
final class AllInOneBar: NSObject, SelectionAccessory {
    let view: NSView
    private weak var overlay: SelectionOverlay?
    private var tiles: [String: HUDTileButton] = [:]
    private let sizeGroup: HUDSizeGroup

    init(overlay: SelectionOverlay) {
        self.overlay = overlay
        sizeGroup = HUDSizeGroup(overlay: overlay, showFit: false)
        let container = NSView()
        view = container
        super.init()
        let modes: [(String, String, String)] = [
            ("area", "viewfinder", "Area"), ("fullscreen", "display", "Fullscreen"), ("window", "macwindow", "Window"),
            ("scrolling", "arrow.down.to.line.compact", "Scrolling"), ("timer", "timer", "Timer"),
            ("ocr", "textformat", "OCR"), ("recording", "video", "Recording"),
        ]
        var buttons: [NSView] = []
        for (id, sym, label) in modes {
            let b = HUDTileButton(symbol: sym, label: label, target: self, action: #selector(tileTapped(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(id)
            tiles[id] = b
            buttons.append(b)
        }
        let tileStack = NSStackView(views: buttons)
        tileStack.spacing = 2
        tileStack.edgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6)
        let tileSize = tileStack.fittingSize
        let left = Theme.hudBackground(frame: NSRect(origin: .zero, size: tileSize))
        tileStack.frame = left.bounds
        left.addSubview(tileStack)

        sizeGroup.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 8)
        let sgSize = NSSize(width: sizeGroup.fittingSize.width, height: tileSize.height)
        let right = Theme.hudBackground(frame: NSRect(x: tileSize.width + 10, y: 0, width: sgSize.width, height: sgSize.height))
        sizeGroup.frame = right.bounds
        right.addSubview(sizeGroup)

        container.frame = NSRect(x: 0, y: 0, width: tileSize.width + 10 + sgSize.width, height: tileSize.height)
        container.addSubview(left)
        container.addSubview(right)
        container.appearance = NSAppearance(named: .darkAqua)
        container.shadow = hudGroupShadow()
    }

    func selectionChanged(_ o: SelectionOverlay) {
        tiles["window"]?.isOn = o.mode == .window
        tiles["area"]?.isOn = o.mode != .window
        sizeGroup.update(from: o)
    }

    @objc private func tileTapped(_ b: HUDTileButton) {
        guard let o = overlay, let id = b.identifier?.rawValue else { return }
        switch id {
        case "window": o.setMode(o.mode == .window ? .area : .window)
        case "fullscreen": o.confirmFullscreen(action: "fullscreen")
        case "area":
            if o.mode == .window { o.setMode(.area) } else { o.confirm(action: "area") }
        default: o.confirm(action: id)
        }
    }
}
