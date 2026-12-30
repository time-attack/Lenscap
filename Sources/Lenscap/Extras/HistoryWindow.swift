import AppKit

/// Capture History: a full-screen overlay on the active screen with filter pills and a thumbnail carousel.
@MainActor
enum HistoryWindow {
    private static var overlay: HistoryOverlayWindow?

    static func show() {
        HistoryStore.shared.prune()
        if let o = overlay { o.dismiss(); return }
        let o = HistoryOverlayWindow(screen: NSScreen.underMouse)
        overlay = o
        o.present()
    }

    fileprivate static func didClose(_ o: HistoryOverlayWindow) { if overlay === o { overlay = nil } }
}

enum HistoryFilterKind: String, CaseIterable, Identifiable {
    case all = "All", screenshots = "Screenshots", recordings = "Videos", gifs = "GIFs"
    var id: String { rawValue }
    func includes(_ k: CaptureKind) -> Bool {
        switch self {
        case .all: return true
        case .screenshots: return !k.isVideo
        case .recordings: return k == .video
        case .gifs: return k == .gif
        }
    }
}

// MARK: - Overlay window

final class HistoryOverlayWindow: NSPanel {
    private let root: HistoryOverlayView

    init(screen: NSScreen) {
        root = HistoryOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)
        root.owner = self
        contentView = root
    }

    override var canBecomeKey: Bool { true }

    func present() {
        alphaValue = 0
        orderFrontRegardless()
        makeKey()
        makeFirstResponder(root)
        root.reload(keepSelection: false)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; animator().alphaValue = 1 }
    }

    func dismiss() {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; animator().alphaValue = 0 }, completionHandler: {
            MainActor.assumeIsolated {
                self.orderOut(nil)
                HistoryWindow.didClose(self)
            }
        })
    }

    override func resignKey() {
        super.resignKey()
        // Clicking another app closes the overlay (like a modal browser of captures).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.isVisible, !self.isKeyWindow, !self.root.menuOpen, NSApp.modalWindow == nil else { return }
            if NSApp.keyWindow == nil || NSApp.keyWindow?.level ?? .normal < self.level { self.dismiss() }
        }
    }
}

final class HistoryOverlayView: NSView {
    weak var owner: HistoryOverlayWindow?
    private let blur = NSVisualEffectView()
    private let dim = NSView()
    private var pills: [HistoryPill] = []
    private let pillStack = NSStackView()
    private let clearButton = NSButton()
    private let hint = NSTextField(labelWithString: "← → to browse   ↩ Restore   ⌫ Delete   Space Quick Look   Esc Close")
    private let empty = NSStackView()
    private let restore = HistoryPill(title: "Restore", symbol: "return")
    private let carousel = NSView()
    private var tiles: [HistoryTile] = []
    private(set) var items: [CapturedItem] = []
    private var filter: HistoryFilterKind = .all
    private var selected = 0
    private var scrollAccum: CGFloat = 0
    var menuOpen = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        blur.material = .fullScreenUI
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.frame = bounds
        blur.autoresizingMask = [.width, .height]
        addSubview(blur)
        dim.wantsLayer = true
        dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.38).cgColor
        dim.frame = bounds
        dim.autoresizingMask = [.width, .height]
        addSubview(dim)

        carousel.frame = bounds
        carousel.wantsLayer = true
        addSubview(carousel)

        for f in HistoryFilterKind.allCases {
            let p = HistoryPill(title: f.rawValue, symbol: nil)
            p.target = self
            p.action = #selector(filterTapped(_:))
            p.identifier = NSUserInterfaceItemIdentifier(f.rawValue)
            pills.append(p)
            pillStack.addArrangedSubview(p)
        }
        pillStack.spacing = 10
        addSubview(pillStack)

        restore.isPrimary = true
        restore.target = self
        restore.action = #selector(restoreTapped)
        addSubview(restore)

        clearButton.title = "Clear History"
        clearButton.bezelStyle = .rounded
        clearButton.controlSize = .regular
        clearButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        clearButton.imagePosition = .imageLeading
        clearButton.target = self
        clearButton.action = #selector(clearTapped)
        addSubview(clearButton)

        hint.font = .systemFont(ofSize: 12, weight: .medium)
        hint.textColor = NSColor.white.withAlphaComponent(0.5)
        hint.alignment = .center
        addSubview(hint)

        let icon = NSImageView(image: NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 44, weight: .light))!)
        icon.contentTintColor = NSColor.white.withAlphaComponent(0.55)
        let t1 = NSTextField(labelWithString: "No captures yet")
        t1.font = .systemFont(ofSize: 20, weight: .semibold)
        t1.textColor = .white
        let t2 = NSTextField(labelWithString: "Screenshots and recordings you take will show up here.")
        t2.font = .systemFont(ofSize: 13)
        t2.textColor = NSColor.white.withAlphaComponent(0.6)
        for v in [icon, t1, t2] { empty.addArrangedSubview(v) }
        empty.orientation = .vertical
        empty.spacing = 10
        empty.isHidden = true
        addSubview(empty)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: data

    func reload(keepSelection: Bool) {
        let prevID = keepSelection && selected < items.count ? items[selected].id : nil
        items = HistoryStore.shared.items.filter { filter.includes($0.kind) }
        tiles.forEach { $0.removeFromSuperview() }
        tiles = items.map { item in
            let t = HistoryTile(item: item)
            t.owner = self
            carousel.addSubview(t)
            return t
        }
        if let prevID, let i = items.firstIndex(where: { $0.id == prevID }) { selected = i }
        selected = min(max(0, selected), max(0, items.count - 1))
        for p in pills { p.isSelectedPill = p.identifier?.rawValue == filter.rawValue }
        empty.isHidden = !items.isEmpty
        restore.isHidden = items.isEmpty
        clearButton.isEnabled = !HistoryStore.shared.items.isEmpty
        layoutChrome()
        layoutTiles(animated: false)
        loadVisibleThumbs()
    }

    private func loadVisibleThumbs() {
        guard !tiles.isEmpty else { return }
        let lo = max(0, selected - 7), hi = min(tiles.count - 1, selected + 7)
        for i in lo...hi where tiles[i].thumb == nil {
            let t = tiles[i]
            Task { @MainActor in
                if let img = await HistoryStore.shared.thumbnail(for: t.item) {
                    t.thumb = img
                    self.layoutTiles(animated: false)
                }
            }
        }
    }

    // MARK: layout

    var tileHeight: CGFloat { min(360, bounds.height * 0.3) }

    private func layoutChrome() {
        let ps = pillStack.fittingSize
        pillStack.frame = NSRect(x: bounds.midX - ps.width / 2, y: bounds.maxY - 120 - ps.height, width: ps.width, height: ps.height)
        clearButton.sizeToFit()
        clearButton.frame.origin = NSPoint(x: bounds.maxX - clearButton.frame.width - 32, y: bounds.maxY - 64 - clearButton.frame.height)
        hint.sizeToFit()
        hint.frame.origin = NSPoint(x: bounds.midX - hint.frame.width / 2, y: 48)
        let es = empty.fittingSize
        empty.frame = NSRect(x: bounds.midX - es.width / 2, y: bounds.midY - es.height / 2, width: es.width, height: es.height)
    }

    func layoutTiles(animated: Bool) {
        guard !tiles.isEmpty else { return }
        let H = tileHeight
        let spacing: CGFloat = 36
        let widths = tiles.map { $0.width(forHeight: H) }
        var xs: [CGFloat] = []
        var x: CGFloat = 0
        for w in widths { xs.append(x); x += w + spacing }
        let selCenter = xs[selected] + widths[selected] / 2
        let offset = bounds.midX - selCenter
        let y = bounds.midY - H / 2 + 20
        let captionH: CGFloat = 40
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = animated ? 0.22 : 0
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            ctx.allowsImplicitAnimation = animated
            for (i, t) in tiles.enumerated() {
                let f = NSRect(x: xs[i] + offset, y: y - captionH, width: widths[i], height: H + captionH)
                t.isSelectedTile = i == selected
                if animated { t.animator().frame = f } else { t.frame = f }
                t.alphaValue = abs(i - selected) > 4 ? 0.45 : 1
            }
        }
        let rs = restore.fittingSize
        let rw = rs.width + 8
        let sf = NSRect(x: xs[selected] + offset, y: y, width: widths[selected], height: H)
        restore.frame = NSRect(x: sf.midX - rw / 2, y: y - captionH - 46, width: rw, height: 34)
    }

    override func layout() {
        super.layout()
        layoutChrome()
        layoutTiles(animated: false)
    }

    // MARK: selection

    func select(_ i: Int) {
        guard !items.isEmpty else { return }
        let n = min(max(0, i), items.count - 1)
        guard n != selected else { return }
        selected = n
        layoutTiles(animated: true)
        loadVisibleThumbs()
    }

    func index(of tile: HistoryTile) -> Int? { tiles.firstIndex { $0 === tile } }
    var current: CapturedItem? { selected < items.count ? items[selected] : nil }

    // MARK: actions

    @objc private func filterTapped(_ p: HistoryPill) {
        guard let raw = p.identifier?.rawValue, let f = HistoryFilterKind(rawValue: raw), f != filter else { return }
        filter = f
        selected = 0
        reload(keepSelection: false)
    }

    @objc func restoreTapped() {
        guard let item = current else { return }
        owner?.dismiss()
        Hub.showQuickAccess(item)
    }

    @objc private func clearTapped() {
        let a = NSAlert()
        a.messageText = "Clear capture history?"
        a.informativeText = "This removes Lenscap's history copies. Files you saved elsewhere aren't touched."
        a.addButton(withTitle: "Clear History")
        a.addButton(withTitle: "Cancel")
        a.buttons.first?.hasDestructiveAction = true
        menuOpen = true
        let r = a.runModal()
        menuOpen = false
        owner?.makeKey()
        if r == .alertFirstButtonReturn { HistoryStore.shared.clear(); reload(keepSelection: false) }
    }

    func open(_ item: CapturedItem) { NSWorkspace.shared.open(item.url); owner?.dismiss() }

    func delete(_ item: CapturedItem) {
        HistoryStore.shared.remove(item)
        reload(keepSelection: false)
    }

    func copy(_ item: CapturedItem) {
        if item.kind.isVideo || item.kind == .gif { Output.copyFile(item.url) }
        else if let img = NSImage(contentsOf: item.url), let cg = ImageUtil.cgImage(img) { Output.copy(image: cg, fileURL: item.url) }
        HUD.show("Copied", symbol: "doc.on.clipboard")
    }

    func edit(_ item: CapturedItem) {
        owner?.dismiss()
        if item.kind == .video { Hub.editVideo(item.url) }
        else if let img = NSImage(contentsOf: item.url) { Hub.annotate(img, item.url) }
    }

    func pin(_ item: CapturedItem, thumb: NSImage?) {
        owner?.dismiss()
        if let img = item.kind == .video ? thumb : NSImage(contentsOf: item.url) { Hub.pin(img) }
    }

    func menu(for item: CapturedItem, thumb: NSImage?) -> NSMenu {
        let m = NSMenu()
        let target = HistoryMenuTarget(view: self, item: item, thumb: thumb)
        func add(_ t: String, _ sym: String, _ sel: Selector) {
            let i = NSMenuItem(title: t, action: sel, keyEquivalent: "")
            i.target = target
            i.representedObject = target   // keep the target alive while the menu is open
            i.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
            m.addItem(i)
        }
        add("Restore", "arrow.uturn.backward", #selector(HistoryMenuTarget.restore))
        add("Open", "arrow.up.forward.app", #selector(HistoryMenuTarget.open))
        add("Copy", "doc.on.doc", #selector(HistoryMenuTarget.copyItem))
        add(item.kind == .video ? "Edit Video" : "Annotate", item.kind == .video ? "scissors" : "pencil.tip", #selector(HistoryMenuTarget.edit))
        add("Pin to the Screen", "pin", #selector(HistoryMenuTarget.pin))
        add("Show in Finder", "folder", #selector(HistoryMenuTarget.reveal))
        m.addItem(.separator())
        add("Delete", "trash", #selector(HistoryMenuTarget.delete))
        return m
    }

    // MARK: input

    override func keyDown(with e: NSEvent) {
        switch Int(e.keyCode) {
        case 53: owner?.dismiss()
        case 123: select(selected - 1)
        case 124: select(selected + 1)
        case 36, 76: restoreTapped()
        case 51, 117: if let i = current { delete(i) }
        case 49: if let i = current { NSWorkspace.shared.open(i.url) }
        case 48: // Tab cycles filters
            let all = HistoryFilterKind.allCases
            let i = all.firstIndex(of: filter) ?? 0
            filter = all[(i + (e.modifierFlags.contains(.shift) ? all.count - 1 : 1)) % all.count]
            selected = 0
            reload(keepSelection: false)
        default:
            if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "c", let i = current { copy(i) }
            else if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "w" { owner?.dismiss() }
            else { super.keyDown(with: e) }
        }
    }

    override func scrollWheel(with e: NSEvent) {
        let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? -e.scrollingDeltaX : -e.scrollingDeltaY
        scrollAccum += e.hasPreciseScrollingDeltas ? d : d * 12
        let step: CGFloat = 60
        while scrollAccum > step { scrollAccum -= step; select(selected + 1) }
        while scrollAccum < -step { scrollAccum += step; select(selected - 1) }
        if e.phase == .ended || e.momentumPhase == .ended { scrollAccum = 0 }
    }

    override func mouseDown(with e: NSEvent) {
        // Click on empty backdrop closes.
        owner?.dismiss()
    }
}

/// Retains context for menu actions.
final class HistoryMenuTarget: NSObject {
    weak var view: HistoryOverlayView?
    let item: CapturedItem
    let thumb: NSImage?
    init(view: HistoryOverlayView, item: CapturedItem, thumb: NSImage?) { self.view = view; self.item = item; self.thumb = thumb }
    @MainActor @objc func restore() { view?.owner?.dismiss(); Hub.showQuickAccess(item) }
    @MainActor @objc func open() { view?.open(item) }
    @MainActor @objc func copyItem() { view?.copy(item) }
    @MainActor @objc func edit() { view?.edit(item) }
    @MainActor @objc func pin() { view?.pin(item, thumb: thumb) }
    @MainActor @objc func reveal() { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
    @MainActor @objc func delete() { view?.delete(item) }
}

// MARK: - Tile

final class HistoryTile: NSView {
    let item: CapturedItem
    weak var owner: HistoryOverlayView?
    var thumb: NSImage? { didSet { imageLayer.contents = thumb.flatMap { ImageUtil.cgImage($0) }; needsLayout = true } }
    var isSelectedTile = false { didSet { if oldValue != isSelectedTile { updateRing() } } }
    private let card = NSView()
    private let imageLayer = CALayer()
    private let ring = CALayer()
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let badge = NSImageView()

    init(item: CapturedItem) {
        self.item = item
        super.init(frame: .zero)
        wantsLayer = true
        card.wantsLayer = true
        card.layer?.cornerRadius = 16
        card.layer?.cornerCurve = .continuous
        card.layer?.masksToBounds = true
        card.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.minificationFilter = .trilinear
        card.layer?.addSublayer(imageLayer)
        addSubview(card)
        ring.borderColor = NSColor.systemBlue.cgColor
        ring.borderWidth = 4
        ring.cornerRadius = 20
        ring.cornerCurve = .continuous
        ring.isHidden = true
        layer?.addSublayer(ring)

        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .white
        title.alignment = .center
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = NSColor.white.withAlphaComponent(0.55)
        subtitle.alignment = .center
        addSubview(title)
        addSubview(subtitle)
        title.stringValue = item.kind == .video ? "Video" : (item.kind == .gif ? "GIF" : "\(item.kind.label) Screenshot")
        subtitle.stringValue = HistoryTile.dateString(item.date)

        if item.kind == .video || item.kind == .gif {
            badge.image = NSImage(systemSymbolName: item.kind == .video ? "play.circle.fill" : "photo.stack.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 26, weight: .regular).applying(.init(paletteColors: [.white, NSColor.black.withAlphaComponent(0.45)])))
            addSubview(badge)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    static func dateString(_ d: Date) -> String {
        let f = DateFormatter()
        f.doesRelativeDateFormatting = true
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: d)
    }

    func width(forHeight h: CGFloat) -> CGFloat {
        guard let s = thumb?.size, s.height > 0 else { return h * 1.5 }
        return min(h * 1.9, max(h * 0.62, h * s.width / s.height))
    }

    override func layout() {
        super.layout()
        let captionH: CGFloat = 40
        let cf = NSRect(x: 0, y: captionH, width: bounds.width, height: bounds.height - captionH)
        card.frame = cf
        CATransaction.begin(); CATransaction.setDisableActions(true)
        imageLayer.frame = card.bounds
        ring.frame = cf.insetBy(dx: -7, dy: -7)
        CATransaction.commit()
        title.frame = NSRect(x: 0, y: 18, width: bounds.width, height: 16)
        subtitle.frame = NSRect(x: 0, y: 2, width: bounds.width, height: 15)
        badge.frame = NSRect(x: cf.midX - 20, y: cf.midY - 20, width: 40, height: 40)
    }

    private func updateRing() {
        ring.isHidden = !isSelectedTile
        title.textColor = isSelectedTile ? .white : NSColor.white.withAlphaComponent(0.75)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        guard let o = owner, let i = o.index(of: self) else { return }
        if e.clickCount >= 2 { o.open(item); return }
        if o.current?.id == item.id { return }
        o.select(i)
    }
    override func rightMouseDown(with e: NSEvent) {
        guard let o = owner else { return }
        if let i = o.index(of: self) { o.select(i) }
        o.menuOpen = true
        NSMenu.popUpContextMenu(o.menu(for: item, thumb: thumb), with: e, for: self)
        o.menuOpen = false
        o.window?.makeKey()
    }
}

// MARK: - Pill

final class HistoryPill: NSButton {
    var isSelectedPill = false { didSet { needsDisplay = true } }
    var isPrimary = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    private let label: String
    private let symbol: String?

    init(title: String, symbol: String?) {
        label = title
        self.symbol = symbol
        super.init(frame: .zero)
        isBordered = false
        self.title = ""
        setButtonType(.momentaryPushIn)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var pillFont: NSFont { .systemFont(ofSize: isPrimary ? 15 : 16, weight: .semibold) }
    override var intrinsicContentSize: NSSize {
        let w = (label as NSString).size(withAttributes: [.font: pillFont]).width + (symbol == nil ? 0 : 24)
        return NSSize(width: w + 40, height: isPrimary ? 34 : 38)
    }
    override var fittingSize: NSSize { intrinsicContentSize }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let blue = isPrimary || isSelectedPill
        let fill: NSColor = blue ? NSColor.systemBlue.blended(withFraction: hovering ? 0.12 : 0, of: .white)!
            : NSColor.white.withAlphaComponent(hovering ? 0.22 : 0.14)
        fill.setFill()
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        let attr: [NSAttributedString.Key: Any] = [.font: pillFont, .foregroundColor: NSColor.white]
        let s = NSAttributedString(string: label, attributes: attr)
        let sz = s.size()
        var x = (bounds.width - sz.width) / 2
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .bold)) {
            x += 12
            let tinted = NSImage(size: img.size, flipped: false) { rect in img.draw(in: rect); NSColor.white.set(); rect.fill(using: .sourceAtop); return true }
            tinted.draw(in: NSRect(x: x - 22, y: (bounds.height - img.size.height) / 2, width: img.size.width, height: img.size.height))
        }
        s.draw(at: NSPoint(x: x, y: (bounds.height - sz.height) / 2))
    }
}
