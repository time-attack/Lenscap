import AppKit

enum SelectionMode { case area, window, areaOrWindow }

struct SelectionAction {
    let id: String
    let title: String
    let symbol: String
    init(_ id: String, _ title: String, _ symbol: String) { self.id = id; self.title = title; self.symbol = symbol }
}

/// A HUD view attached to an adjustable selection (All-In-One bar, recording panel). Receives selection updates.
@MainActor
protocol SelectionAccessory: AnyObject {
    var view: NSView { get }
    /// Called whenever the selection, mode or drag state changes.
    func selectionChanged(_ overlay: SelectionOverlay)
}

struct SelectionOptions {
    var mode: SelectionMode = .areaOrWindow
    /// Keep the selection on screen with resize handles + a selToolbar; confirm with Return or an action button.
    var adjustable = false
    /// Toolbar buttons for adjustable mode. Return/Enter picks the first one.
    var actions: [SelectionAction] = []
    /// Pre-filled selection (Cocoa global coordinates).
    var initialRect: CGRect? = nil
    var freeze = Prefs.bool(PrefKey.freezeScreen)
    var showCrosshair = Prefs.bool(PrefKey.showCrosshair) && Prefs.string(PrefKey.crosshairMode) != "disabled"
    /// The magnifier is only available together with the crosshair.
    var showMagnifier = Prefs.bool(PrefKey.showMagnifier) && Prefs.bool(PrefKey.showCrosshair) && Prefs.string(PrefKey.crosshairMode) != "disabled"
    /// Action used for ⌥Return (e.g. "gif" in the recording panel).
    var altReturnAction: String? = nil
    /// Custom HUD (replaces the plain action toolbar) built once the overlay is up.
    var accessory: (@MainActor (SelectionOverlay) -> SelectionAccessory)? = nil
    /// Fixed aspect ratio (width / height) while dragging.
    var aspectRatio: CGFloat? = nil
    var hint: String? = nil
}

struct SelectionResult {
    let screen: NSScreen
    /// Selected rect in Cocoa global coordinates (points).
    let rect: CGRect
    /// Window under the selection when a window was picked.
    let windowID: CGWindowID?
    /// Full-display image captured when the overlay opened (pixels).
    let frozenImage: CGImage?
    /// Pixels per point of `frozenImage`.
    let scale: CGFloat
    /// Whether the screen was frozen during selection (then `croppedFrozen()` is the canonical capture).
    let frozen: Bool
    /// Toolbar action chosen in adjustable mode (nil for plain selection).
    let action: String?
    /// ⇧ was held when a window was picked: capture it transparent (no background / preset).
    var transparent: Bool = false

    var displayID: CGDirectDisplayID { screen.displayID }

    /// Selection in display-local, top-left-origin points (what ScreenCaptureKit's sourceRect wants).
    var displayRect: CGRect {
        let f = screen.frame
        let local = rect.offsetBy(dx: -f.minX, dy: -f.minY)
        return CGRect(x: local.minX, y: f.height - local.maxY, width: local.width, height: local.height).integral
    }

    func croppedFrozen() -> CGImage? {
        guard let img = frozenImage else { return nil }
        let r = displayRect
        let px = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale).integral
        return img.cropping(to: px)
    }

    /// Produce the final still image for this selection (frozen crop, fresh area capture, or window capture).
    @MainActor
    func captureStill() async -> (CGImage, CaptureKind)? {
        if let wid = windowID {
            do {
                let (img, s) = try await ScreenCapturer.capture(windowID: wid, shadow: Prefs.bool(PrefKey.windowShadow),
                                                                showCursor: Prefs.bool(PrefKey.showCursor))
                if transparent { CaptureContext.skipBackground = true; return (img, .window) }
                return (ImageUtil.windowComposite(img, scale: s, screen: screen), .window)
            } catch { /* fall back to area */ }
        }
        if frozen, let c = croppedFrozen() { return (c, .area) }
        try? await Task.sleep(nanoseconds: 60_000_000) // let overlay windows disappear
        if let img = try? await ScreenCapturer.capture(displayID: displayID, rect: displayRect,
                                                        showCursor: Prefs.bool(PrefKey.showCursor)) {
            return (img, .area)
        }
        if let c = croppedFrozen() { return (c, .area) }
        return nil
    }
}

/// Full-screen selection UI on every display. Use `SelectionOverlay.begin`.
@MainActor
final class SelectionOverlay {
    private static var current: SelectionOverlay?
    static var isActive: Bool { current != nil }

    static func begin(_ options: SelectionOptions = SelectionOptions(), completion: @escaping (SelectionResult?) -> Void) {
        guard current == nil else { return }
        guard ScreenCapturer.hasPermission else {
            ScreenCapturer.requestPermission()
            HUD.show("Allow Screen Recording for Lenscap in System Settings", symbol: "lock.shield", duration: 3)
            completion(nil)
            return
        }
        let o = SelectionOverlay(options: options, completion: completion)
        current = o
        Task { await o.start() }
    }

    static func cancelActive() { current?.finish(nil) }

    /// Detached instance for previews / tests (no windows, never started).
    static func makePreview(_ options: SelectionOptions, selection: CGRect?) -> SelectionOverlay {
        let o = SelectionOverlay(options: options, completion: { _ in })
        o.selection = selection
        o.selectionScreen = NSScreen.main
        o.confirmedAdjustable = selection != nil
        return o
    }

    // MARK: state
    let options: SelectionOptions
    private let completion: (SelectionResult?) -> Void
    private var windows: [OverlayWindow] = []
    private var images: [CGDirectDisplayID: CGImage] = [:]
    private(set) var windowList: [ScreenCapturer.WindowInfo] = []

    var mode: SelectionMode
    var selection: CGRect?          // Cocoa global
    var selectionScreen: NSScreen?
    var hoverWindow: ScreenCapturer.WindowInfo?
    var mouse: CGPoint = NSEvent.mouseLocation
    var dragging = false
    var confirmedAdjustable = false  // selection exists & idle with handles/selToolbar
    private var dragStart: CGPoint = .zero
    private var dragOrigRect: CGRect = .zero
    private var dragKind: DragKind = .new
    private var finished = false
    private var lastDragPoint: CGPoint = .zero
    /// Space held while dragging a new selection moves it instead of resizing.
    var spaceMoving = false
    /// Live aspect-ratio lock (width / height); seeded from options, changeable from accessories.
    var aspectRatio: CGFloat?
    private(set) var accessory: SelectionAccessory?
    /// Called on every change; accessories may also observe through `selectionChanged`.
    var onChange: (() -> Void)?

    enum DragKind { case new, move, handle(Int) }

    private init(options: SelectionOptions, completion: @escaping (SelectionResult?) -> Void) {
        self.options = options
        self.completion = completion
        self.mode = options.mode
        self.aspectRatio = options.aspectRatio
    }

    private func start() async {
        windowList = ScreenCapturer.onScreenWindows()
        // Grab every display first (used for freeze + magnifier).
        await withTaskGroup(of: (CGDirectDisplayID, CGImage?).self) { g in
            for s in NSScreen.screens {
                let id = s.displayID
                g.addTask { (id, try? await ScreenCapturer.capture(displayID: id)) }
            }
            for await (id, img) in g { if let img { images[id] = img } }
        }
        for s in NSScreen.screens {
            let w = OverlayWindow(screen: s, controller: self, image: images[s.displayID])
            windows.append(w)
            w.orderFrontRegardless()
        }
        if let r = options.initialRect, let s = NSScreen.screens.first(where: { $0.frame.intersects(r) }) {
            selection = r.intersection(s.frame)
            selectionScreen = s
            confirmedAdjustable = options.adjustable
        }
        if let build = options.accessory { accessory = build(self) }
        NSApp.activate()
        let key = windows.first { $0.targetScreen == NSScreen.underMouse } ?? windows.first
        key?.makeKey()
        NSCursor.crosshair.set()
        updateHover()
        refresh()
    }

    func image(for screen: NSScreen) -> CGImage? { images[screen.displayID] }

    func refresh() {
        for w in windows { w.overlayView.needsDisplay = true; w.updateSelToolbar() }
        placeAccessory()
        accessory?.selectionChanged(self)
        onChange?()
    }

    /// Screen currently showing the selection (or the one under the mouse).
    var activeScreen: NSScreen { selectionScreen ?? NSScreen.underMouse }

    /// Position the accessory below the selection (above / inside when there is no room); bottom-centre with no selection.
    private func placeAccessory() {
        guard let acc = accessory else { return }
        let v = acc.view
        let screen = (selection != nil ? selectionScreen : nil) ?? NSScreen.underMouse
        guard let win = windows.first(where: { $0.targetScreen == screen }), let content = win.contentView else { return }
        if v.superview !== content { v.removeFromSuperview(); content.addSubview(v) }
        v.isHidden = dragging
        let size = v.fittingSize.width > 0 ? v.fittingSize : v.frame.size
        let sf = screen.frame
        var origin: NSPoint
        if let sel = selection, sel.width > 0 {
            let local = sel.offsetBy(dx: -sf.minX, dy: -sf.minY)
            origin = NSPoint(x: local.midX - size.width / 2, y: local.minY - size.height - 14)
            if origin.y < 12 { origin.y = local.maxY + 14 }
            if origin.y + size.height > sf.height - 30 { origin.y = local.minY + 14 }
        } else {
            origin = NSPoint(x: sf.width / 2 - size.width / 2, y: 70)
        }
        origin.x = min(max(10, origin.x), sf.width - size.width - 10)
        origin.y = min(max(10, origin.y), sf.height - size.height - 10)
        v.frame = NSRect(origin: origin, size: size)
    }

    /// Switch between area and window picking (All-In-One "Window" tile, Space key).
    func setMode(_ m: SelectionMode) {
        mode = m
        if m == .window { selection = nil; confirmedAdjustable = false }
        updateHover(); refresh()
    }

    /// Apply an aspect ratio to the current selection (keeps its centre and width when possible).
    func applyAspect(_ ratio: CGFloat?) {
        aspectRatio = ratio
        guard let r = ratio, var sel = selection else { refresh(); return }
        let bounds = activeScreen.frame
        var w = sel.width, h = w / r
        if h > bounds.height { h = bounds.height; w = h * r }
        let c = CGPoint(x: sel.midX, y: sel.midY)
        sel = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        sel.origin.x = min(max(sel.minX, bounds.minX), bounds.maxX - sel.width)
        sel.origin.y = min(max(sel.minY, bounds.minY), bounds.maxY - sel.height)
        selection = sel.integral
        refresh()
    }

    /// Select a fixed size centred on the current selection (or the screen).
    func applyFixedSize(_ size: CGSize) {
        let bounds = activeScreen.frame
        let c = selection.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let w = min(size.width, bounds.width), h = min(size.height, bounds.height)
        var r = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        r.origin.x = min(max(r.minX, bounds.minX), bounds.maxX - r.width)
        r.origin.y = min(max(r.minY, bounds.minY), bounds.maxY - r.height)
        selection = r.integral
        selectionScreen = activeScreen
        confirmedAdjustable = options.adjustable
        refresh()
    }

    /// Finish with the whole screen under the selection/mouse.
    func confirmFullscreen(action: String?) {
        let s = activeScreen
        finish(makeResult(rect: s.frame, screen: s, windowID: nil, action: action))
    }

    /// Make the overlay window key again (after a popup menu etc.) so Return / Esc keep working.
    func refocus() {
        (windows.first { $0.targetScreen == activeScreen } ?? windows.first)?.makeKey()
    }

    // MARK: finishing

    func finish(_ result: SelectionResult?) {
        guard !finished else { return }
        finished = true
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        SelectionOverlay.current = nil
        NSCursor.arrow.set()
        if let r = result, r.windowID == nil { Prefs.lastAreaRect = r.rect }
        completion(result)
    }

    func confirm(action: String?) {
        if let sel = selection, sel.width >= 2, sel.height >= 2, let s = selectionScreen {
            finish(makeResult(rect: sel, screen: s, windowID: nil, action: action ?? options.actions.first?.id))
        } else if let w = hoverWindow, mode != .area {
            pickWindow(w, action: action ?? options.actions.first?.id)
        } else if options.adjustable || mode == .area {
            // Return with no selection = whole screen under the mouse
            let s = NSScreen.underMouse
            finish(makeResult(rect: s.frame, screen: s, windowID: nil, action: action ?? options.actions.first?.id))
        }
    }

    private func makeResult(rect: CGRect, screen: NSScreen, windowID: CGWindowID?, action: String?) -> SelectionResult {
        let img = images[screen.displayID]
        let scale = img.map { CGFloat($0.width) / screen.frame.width } ?? screen.backingScaleFactor
        return SelectionResult(screen: screen, rect: rect.integral, windowID: windowID, frozenImage: img, scale: scale,
                               frozen: options.freeze, action: action)
    }

    private func pickWindow(_ w: ScreenCapturer.WindowInfo, action: String?) {
        let transparent = NSEvent.modifierFlags.contains(.shift)
        let cocoa = Geometry.cocoaRect(fromCG: w.frame)
        let screen = NSScreen.screens.max { a, b in
            a.frame.intersection(cocoa).width * a.frame.intersection(cocoa).height <
            b.frame.intersection(cocoa).width * b.frame.intersection(cocoa).height
        } ?? NSScreen.underMouse
        var r = makeResult(rect: cocoa, screen: screen, windowID: w.id, action: action)
        r.transparent = transparent
        CaptureContext.windowTitle = w.title.isEmpty ? nil : w.title
        CaptureContext.appName = w.owner.isEmpty ? nil : w.owner
        finish(r)
    }

    // MARK: input

    func updateHover() {
        guard mode != .area || (options.mode == .areaOrWindow && selection == nil) else { hoverWindow = nil; return }
        if dragging || confirmedAdjustable { hoverWindow = nil; return }
        let p = CGPoint(x: mouse.x, y: Geometry.primaryHeight - mouse.y)
        hoverWindow = windowList.first { $0.frame.contains(p) }
    }

    func handles(for r: CGRect) -> [CGRect] {
        let s: CGFloat = 10
        let pts = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                   CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY),
                   CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
        return pts.map { CGRect(x: $0.x - s / 2, y: $0.y - s / 2, width: s, height: s) }
    }

    func mouseDown(at p: CGPoint, screen: NSScreen) {
        mouse = p
        dragStart = p
        lastDragPoint = p
        spaceMoving = false
        if confirmedAdjustable, let sel = selection {
            if let i = handles(for: sel).firstIndex(where: { $0.insetBy(dx: -4, dy: -4).contains(p) }) {
                dragKind = .handle(i); dragOrigRect = sel; dragging = true; refresh(); return
            }
            if sel.contains(p) { dragKind = .move; dragOrigRect = sel; dragging = true; refresh(); return }
        }
        if mode == .window { return }
        dragKind = .new
        dragging = true
        selectionScreen = screen
        selection = nil
        confirmedAdjustable = false
        refresh()
    }

    func mouseDragged(to p: CGPoint, shift: Bool, option: Bool) {
        mouse = p
        guard dragging else { refresh(); return }
        let bounds = selectionScreen?.frame ?? NSScreen.underMouse.frame
        let delta = CGPoint(x: p.x - lastDragPoint.x, y: p.y - lastDragPoint.y)
        lastDragPoint = p
        if spaceMoving, case .new = dragKind, var r = selection {
            // Hold Space: move the rubber band instead of resizing it.
            r = r.offsetBy(dx: delta.x, dy: delta.y)
            r.origin.x = min(max(r.minX, bounds.minX), bounds.maxX - r.width)
            r.origin.y = min(max(r.minY, bounds.minY), bounds.maxY - r.height)
            dragStart.x += r.minX - (selection?.minX ?? r.minX)
            dragStart.y += r.minY - (selection?.minY ?? r.minY)
            selection = r
            refresh()
            return
        }
        switch dragKind {
        case .new:
            var a = dragStart, b = p
            b.x = min(max(b.x, bounds.minX), bounds.maxX); b.y = min(max(b.y, bounds.minY), bounds.maxY)
            var w = b.x - a.x, h = b.y - a.y
            if let ratio = aspectRatio ?? (shift ? 1 : nil) {
                if abs(w) / ratio > abs(h) { h = (h < 0 ? -1 : 1) * abs(w) / ratio } else { w = (w < 0 ? -1 : 1) * abs(h) * ratio }
            }
            if option { a = CGPoint(x: dragStart.x - w, y: dragStart.y - h); w *= 2; h *= 2 }
            let r = CGRect(x: min(a.x, a.x + w), y: min(a.y, a.y + h), width: abs(w), height: abs(h))
            selection = r.intersection(bounds)
        case .move:
            var r = dragOrigRect.offsetBy(dx: p.x - dragStart.x, dy: p.y - dragStart.y)
            r.origin.x = min(max(r.minX, bounds.minX), bounds.maxX - r.width)
            r.origin.y = min(max(r.minY, bounds.minY), bounds.maxY - r.height)
            selection = r
        case .handle(let i):
            var minX = dragOrigRect.minX, maxX = dragOrigRect.maxX, minY = dragOrigRect.minY, maxY = dragOrigRect.maxY
            let dx = p.x - dragStart.x, dy = p.y - dragStart.y
            if [0, 6, 7].contains(i) { minX += dx }
            if [2, 3, 4].contains(i) { maxX += dx }
            if [0, 1, 2].contains(i) { minY += dy }
            if [4, 5, 6].contains(i) { maxY += dy }
            let r = CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
            selection = r.intersection(bounds)
        }
        refresh()
    }

    func mouseUp(at p: CGPoint) {
        mouse = p
        let moved = hypot(p.x - dragStart.x, p.y - dragStart.y) > 3 || spaceMoving
        let wasDragging = dragging
        dragging = false
        spaceMoving = false
        if case .new = dragKind, !moved || !wasDragging {
            // Click without drag: pick the window under the cursor (window modes), else ignore.
            selection = nil
            if mode != .area || options.mode == .areaOrWindow, let w = hoverWindow ?? windowAt(p) {
                if options.adjustable {
                    let r = Geometry.cocoaRect(fromCG: w.frame)
                    let s = NSScreen.screens.first { $0.frame.contains(CGPoint(x: r.midX, y: r.midY)) } ?? NSScreen.underMouse
                    selection = r.intersection(s.frame); selectionScreen = s; confirmedAdjustable = true
                    refresh(); return
                }
                pickWindow(w, action: nil); return
            }
            updateHover(); refresh(); return
        }
        guard let sel = selection, sel.width >= 2, sel.height >= 2 else { selection = nil; refresh(); return }
        if options.adjustable { confirmedAdjustable = true; refresh(); return }
        if let w = windowAt(CGPoint(x: sel.midX, y: sel.midY)) {
            CaptureContext.windowTitle = w.title.isEmpty ? nil : w.title
            CaptureContext.appName = w.owner.isEmpty ? nil : w.owner
        }
        finish(makeResult(rect: sel, screen: selectionScreen ?? NSScreen.underMouse, windowID: nil, action: nil))
    }

    private func windowAt(_ p: CGPoint) -> ScreenCapturer.WindowInfo? {
        let cg = CGPoint(x: p.x, y: Geometry.primaryHeight - p.y)
        return windowList.first { $0.frame.contains(cg) }
    }

    func mouseMoved(to p: CGPoint) {
        mouse = p
        updateHover()
        refresh()
    }

    func keyDown(_ e: NSEvent) -> Bool {
        switch Int(e.keyCode) {
        case 53: finish(nil); return true                                   // esc
        case 36, 76:                                                        // return / enter (⌥ = alternate)
            confirm(action: e.modifierFlags.contains(.option) ? options.altReturnAction : nil); return true
        case 49:                                                             // space: move while dragging, else toggle window/area
            if dragging, case .new = dragKind { spaceMoving = true; return true }
            if options.mode != .window && !dragging && !e.isARepeat {
                mode = (mode == .area) ? .window : .area
                if mode == .window { selection = nil; confirmedAdjustable = false }
                updateHover(); refresh()
            }
            return true
        case 123, 124, 125, 126:
            guard var r = selection else { return true }
            let step: CGFloat = e.modifierFlags.contains(.shift) ? 10 : 1
            let resize = e.modifierFlags.contains(.option)
            switch Int(e.keyCode) {
            case 123: if resize { r.size.width = max(2, r.width - step) } else { r.origin.x -= step }
            case 124: if resize { r.size.width += step } else { r.origin.x += step }
            case 125: if resize { r.origin.y += step; r.size.height = max(2, r.height - step) } else { r.origin.y -= step }
            default: if resize { r.size.height += step } else { r.origin.y += step }
            }
            selection = r; refresh(); return true
        default: return false
        }
    }

    func keyUp(_ e: NSEvent) {
        if e.keyCode == 49 { spaceMoving = false }
    }

    func setSize(width: CGFloat?, height: CGFloat?) {
        guard var r = selection else { return }
        if let w = width, w > 1 { r.size.width = w }
        if let h = height, h > 1 { let top = r.maxY; r.size.height = h; r.origin.y = top - h }
        selection = r
        refresh()
    }
}

// MARK: - Window & view

final class OverlayWindow: NSPanel {
    let targetScreen: NSScreen
    let overlayView: OverlayView
    private weak var controller: SelectionOverlay?
    private var selToolbar: NSView?
    private var wField: NSTextField?
    private var hField: NSTextField?

    init(screen: NSScreen, controller: SelectionOverlay, image: CGImage?) {
        targetScreen = screen
        self.controller = controller
        overlayView = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        container.wantsLayer = true
        if controller.options.freeze, let image {
            let bg = NSView(frame: container.bounds)
            bg.wantsLayer = true
            bg.layer?.contents = image
            bg.layer?.contentsGravity = .resize
            bg.autoresizingMask = [.width, .height]
            container.addSubview(bg)
        }
        overlayView.controller = controller
        overlayView.screen_ = screen
        overlayView.autoresizingMask = [.width, .height]
        container.addSubview(overlayView)
        contentView = container
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if controller?.keyDown(event) != true { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { controller?.finish(nil) }
    override func keyUp(with event: NSEvent) { controller?.keyUp(event); super.keyUp(with: event) }

    func updateSelToolbar() {
        guard let c = controller else { return }
        let show = c.accessory == nil && c.options.adjustable && c.confirmedAdjustable && !c.dragging && c.selectionScreen == targetScreen && c.selection != nil
        if !show { selToolbar?.removeFromSuperview(); selToolbar = nil; return }
        if selToolbar == nil { buildSelToolbar(c) }
        guard let tb = selToolbar, let sel = c.selection else { return }
        let local = sel.offsetBy(dx: -targetScreen.frame.minX, dy: -targetScreen.frame.minY)
        var origin = NSPoint(x: local.midX - tb.frame.width / 2, y: local.minY - tb.frame.height - 12)
        if origin.y < 8 { origin.y = local.maxY + 12 }
        if origin.y + tb.frame.height > targetScreen.frame.height - 8 { origin.y = local.minY + 12 }
        origin.x = min(max(8, origin.x), targetScreen.frame.width - tb.frame.width - 8)
        tb.setFrameOrigin(origin)
        if wField?.currentEditor() == nil { wField?.stringValue = "\(Int(sel.width))" }
        if hField?.currentEditor() == nil { hField?.stringValue = "\(Int(sel.height))" }
    }

    private func buildSelToolbar(_ c: SelectionOverlay) {
        let bg = Theme.hudBackground(frame: .zero, corner: 12)
        var views: [NSView] = []
        let w = NSTextField(string: ""), h = NSTextField(string: "")
        for f in [w, h] {
            f.alignment = .center
            f.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            f.widthAnchor.constraint(equalToConstant: 54).isActive = true
            f.target = self
            f.action = #selector(sizeEdited)
            f.bezelStyle = .roundedBezel
        }
        wField = w; hField = h
        let x = NSTextField(labelWithString: "×")
        x.textColor = .secondaryLabelColor
        views += [w, x, h]
        for a in c.options.actions {
            let b = NSButton(title: a.title, image: NSImage(systemSymbolName: a.symbol, accessibilityDescription: a.title) ?? NSImage(),
                             target: self, action: #selector(actionTapped(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(a.id)
            b.imagePosition = .imageLeading
            b.bezelStyle = .rounded
            b.controlSize = .regular
            views.append(b)
        }
        let cancel = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Cancel")!, target: self, action: #selector(cancelTapped))
        cancel.bezelStyle = .rounded
        views.append(cancel)
        let stack = NSStackView(views: views)
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        let size = stack.fittingSize
        bg.frame = NSRect(origin: .zero, size: size)
        stack.frame = bg.bounds
        bg.addSubview(stack)
        contentView?.addSubview(bg)
        selToolbar = bg
    }

    @objc private func actionTapped(_ s: NSButton) { controller?.confirm(action: s.identifier?.rawValue) }
    @objc private func cancelTapped() { controller?.finish(nil) }
    @objc private func sizeEdited() {
        controller?.setSize(width: Double(wField?.stringValue ?? "").map { CGFloat($0) },
                            height: Double(hField?.stringValue ?? "").map { CGFloat($0) })
        makeFirstResponder(overlayView)
    }
}

final class OverlayView: NSView {
    weak var controller: SelectionOverlay?
    var screen_: NSScreen!

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate, .mouseEnteredAndExited], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set(); controller?.mouseMoved(to: NSEvent.mouseLocation) }
    override func mouseEntered(with event: NSEvent) { window?.makeKey(); controller?.refresh() }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, controller?.confirmedAdjustable == true { controller?.confirm(action: nil); return }
        controller?.mouseDown(at: NSEvent.mouseLocation, screen: screen_)
    }
    override func mouseDragged(with event: NSEvent) {
        controller?.mouseDragged(to: NSEvent.mouseLocation, shift: event.modifierFlags.contains(.shift), option: event.modifierFlags.contains(.option))
    }
    override func mouseUp(with event: NSEvent) { controller?.mouseUp(at: NSEvent.mouseLocation) }
    override func rightMouseDown(with event: NSEvent) { controller?.finish(nil) }
    override func keyDown(with event: NSEvent) { if controller?.keyDown(event) != true { super.keyDown(with: event) } }

    private func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -screen_.frame.minX, dy: -screen_.frame.minY) }
    private func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - screen_.frame.minX, y: p.y - screen_.frame.minY) }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = controller, let ctx = NSGraphicsContext.current?.cgContext else { return }
        // A near-invisible fill keeps the transparent window hit-testable.
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.004).cgColor)
        ctx.fill(bounds)

        let dim = NSColor.black.withAlphaComponent(0.32).cgColor
        var hole: CGRect?
        if let sel = c.selection, c.selectionScreen == screen_ { hole = local(sel) }

        if let hole {
            ctx.saveGState()
            ctx.addRect(bounds); ctx.addRect(hole)
            ctx.setFillColor(dim)
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
        } else if let w = c.hoverWindow {
            let r = local(Geometry.cocoaRect(fromCG: w.frame))
            ctx.setFillColor(dim); ctx.fill(bounds)
            ctx.clear(r.intersection(bounds))
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.004).cgColor); ctx.fill(r.intersection(bounds))
            ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor); ctx.fill(r)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor); ctx.setLineWidth(2); ctx.stroke(r.insetBy(dx: 1, dy: 1))
            drawLabel(w.owner.isEmpty ? "Window" : w.owner, at: CGPoint(x: r.midX, y: r.midY), centered: true)
        } else if c.mode != .window || c.selection == nil {
            ctx.setFillColor(NSColor.black.withAlphaComponent(c.options.freeze ? 0.12 : 0.06).cgColor)
            ctx.fill(bounds)
        }

        if let hole {
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(hole.insetBy(dx: -0.5, dy: -0.5))
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.4).cgColor)
            ctx.stroke(hole.insetBy(dx: -1.5, dy: -1.5))
            if c.options.adjustable && (c.confirmedAdjustable || c.dragging) {
                for h in c.handles(for: hole) {
                    let p = NSBezierPath(ovalIn: h)
                    NSColor.white.setFill(); p.fill()
                    NSColor.controlAccentColor.setStroke(); p.lineWidth = 1.5; p.stroke()
                }
            }
            let label = "\(Int(hole.width)) × \(Int(hole.height))"
            if c.dragging {
                // Follows the cursor while dragging, like a measuring tape.
                let m = local(c.mouse)
                drawLabel(label, at: CGPoint(x: m.x + 16, y: m.y - 34), centered: false)
            } else if c.accessory == nil {
                let below = hole.minY > 30
                drawLabel(label, at: CGPoint(x: hole.midX, y: below ? hole.minY - 22 : hole.maxY + 6), centered: true)
            }
        }

        let m = local(c.mouse)
        let mouseHere = bounds.contains(m)
        let idle = c.confirmedAdjustable && !c.dragging
        if mouseHere && !idle {
            if c.options.showCrosshair && c.mode != .window {
                ctx.saveGState()
                ctx.setLineWidth(1)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
                ctx.setShadow(offset: .zero, blur: 2, color: NSColor.black.cgColor)
                ctx.move(to: CGPoint(x: 0, y: floor(m.y) + 0.5)); ctx.addLine(to: CGPoint(x: bounds.maxX, y: floor(m.y) + 0.5))
                ctx.move(to: CGPoint(x: floor(m.x) + 0.5, y: 0)); ctx.addLine(to: CGPoint(x: floor(m.x) + 0.5, y: bounds.maxY))
                ctx.strokePath()
                ctx.restoreGState()
            }
            if c.options.showMagnifier && c.mode != .window, let img = c.image(for: screen_) {
                drawMagnifier(ctx: ctx, image: img, at: m)
            }
            if c.selection == nil && !c.dragging {
                let hint = c.options.hint ?? (c.options.mode == .window ? "Click a window · Esc to cancel"
                    : "Drag to select · Space for window mode · Esc to cancel")
                drawLabel(hint, at: CGPoint(x: bounds.midX, y: bounds.maxY - 80), centered: true, large: true)
            }
        }
    }

    private func drawMagnifier(ctx: CGContext, image: CGImage, at m: CGPoint) {
        let scale = CGFloat(image.width) / bounds.width
        let pixels: CGFloat = 15
        let size: CGFloat = 126
        let px = floor(m.x * scale), py = floor((bounds.height - m.y) * scale)
        let src = CGRect(x: px - floor(pixels / 2), y: py - floor(pixels / 2), width: pixels, height: pixels)
        var origin = CGPoint(x: m.x + 24, y: m.y - 24 - size)
        if origin.x + size > bounds.maxX - 4 { origin.x = m.x - 24 - size }
        if origin.y < 30 { origin.y = m.y + 24 }
        let box = CGRect(origin: origin, size: CGSize(width: size, height: size))
        ctx.saveGState()
        let path = CGPath(roundedRect: box, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(path); ctx.clip()
        if let crop = image.cropping(to: src) {
            ctx.interpolationQuality = .none
            // handle edges: draw crop scaled to where it would be inside the 15x15 grid
            let cell = size / pixels
            let dx = (crop.width < Int(pixels) && src.minX < 0) ? (pixels - CGFloat(crop.width)) * cell : 0
            let dyTop = (crop.height < Int(pixels) && src.minY < 0) ? (pixels - CGFloat(crop.height)) * cell : 0
            let r = CGRect(x: box.minX + dx, y: box.maxY - dyTop - CGFloat(crop.height) * cell,
                           width: CGFloat(crop.width) * cell, height: CGFloat(crop.height) * cell)
            ctx.draw(crop, in: r)
            // grid
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
            ctx.setLineWidth(0.5)
            for i in 1..<Int(pixels) {
                let o = CGFloat(i) * cell
                ctx.move(to: CGPoint(x: box.minX + o, y: box.minY)); ctx.addLine(to: CGPoint(x: box.minX + o, y: box.maxY))
                ctx.move(to: CGPoint(x: box.minX, y: box.minY + o)); ctx.addLine(to: CGPoint(x: box.maxX, y: box.minY + o))
            }
            ctx.strokePath()
            let center = CGRect(x: box.minX + floor(pixels / 2) * cell, y: box.minY + floor(pixels / 2) * cell, width: cell, height: cell)
            ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineWidth(1.5); ctx.stroke(center)
            // colour of the centre pixel
            if let one = image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)), let hex = OverlayView.hex(of: one) {
                ctx.restoreGState()
                drawLabel("\(Int(m.x)), \(Int(bounds.height - m.y))  \(hex)", at: CGPoint(x: box.midX, y: box.minY - 22), centered: true, small: true)
                return
            }
        }
        ctx.restoreGState()
    }

    static func hex(of one: CGImage) -> String? {
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return String(format: "#%02X%02X%02X", px[0], px[1], px[2])
    }

    private func drawLabel(_ s: String, at p: CGPoint, centered: Bool, large: Bool = false, small: Bool = false) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: large ? 15 : (small ? 11 : 12), weight: .semibold)
        let attr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let str = NSAttributedString(string: s, attributes: attr)
        let sz = str.size()
        let padX: CGFloat = large ? 14 : 8, padY: CGFloat = large ? 8 : 4
        var r = CGRect(x: centered ? p.x - sz.width / 2 - padX : p.x, y: p.y, width: sz.width + padX * 2, height: sz.height + padY * 2)
        r.origin.x = min(max(4, r.minX), bounds.maxX - r.width - 4)
        r.origin.y = min(max(4, r.minY), bounds.maxY - r.height - 4)
        let bg = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        NSColor.black.withAlphaComponent(0.72).setFill()
        bg.fill()
        str.draw(at: CGPoint(x: r.minX + padX, y: r.minY + padY))
    }
}

// MARK: - Countdown (self-timer & recording)

@MainActor
enum Countdown {
    private static var panel: NSPanel?
    static func run(_ seconds: Int, on screen: NSScreen = NSScreen.underMouse, completion: @escaping () -> Void) {
        guard seconds > 0 else { completion(); return }
        let size = NSSize(width: 160, height: 160)
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.level = .screenSaver; p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .hudWindow; bg.state = .active; bg.appearance = NSAppearance(named: .vibrantDark)
        bg.wantsLayer = true; bg.layer?.cornerRadius = 32
        let label = NSTextField(labelWithString: "\(seconds)")
        label.font = .monospacedDigitSystemFont(ofSize: 84, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 22, width: size.width, height: 110)
        bg.addSubview(label)
        p.contentView = bg
        p.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2))
        p.orderFrontRegardless()
        panel = p
        var left = seconds
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            MainActor.assumeIsolated {
                left -= 1
                if left <= 0 {
                    t.invalidate(); p.orderOut(nil); panel = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { completion() }
                } else {
                    label.stringValue = "\(left)"
                    NSSound(named: "Tink")?.play()
                }
            }
        }
        NSSound(named: "Tink")?.play()
    }
}
