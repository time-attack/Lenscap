import AppKit
import UniformTypeIdentifiers

// MARK: - Public entry point

@MainActor
enum Annotator {
    private static var controllers: [AnnoEditorController] = []

    static func open(image: NSImage, sourceURL: URL?) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            HUD.show("Couldn't open image", symbol: "exclamationmark.triangle")
            return
        }
        var size = image.size
        if size.width < 1 || size.height < 1 { size = CGSize(width: cg.width, height: cg.height) }
        var doc = AnnoDoc(base: cg, baseSize: size)
        doc.background = AnnoDefaults.lastBackground
        present(AnnoEditorController(doc: doc, sourceURL: sourceURL, projectURL: nil))
    }

    static func openProject(url: URL) {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(AnnoProjectFile.self, from: data),
              let cg = AnnoGeo.cgImage(from: file.base) else {
            HUD.show("Couldn't open project", symbol: "exclamationmark.triangle")
            return
        }
        var doc = AnnoDoc(base: cg, baseSize: file.baseSize)
        doc.items = file.items
        doc.background = file.background
        let src = file.sourcePath.map { URL(fileURLWithPath: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        present(AnnoEditorController(doc: doc, sourceURL: src, projectURL: url))
    }

    fileprivate static func present(_ c: AnnoEditorController) {
        controllers.append(c)
        NSApp.activate(ignoringOtherApps: true)
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
        c.didPresent()
    }

    fileprivate static func closed(_ c: AnnoEditorController) {
        controllers.removeAll { $0 === c }
    }
}

// MARK: - Window

final class AnnoWindow: NSWindow {
    weak var editor: AnnoEditorController?

    override func sendEvent(_ event: NSEvent) {
        // Handle Escape before the canvas, crop tool or text editor consumes it.
        // Sheets and modal dialogs retain their own Escape/Cancel behavior.
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.type == .keyDown, event.keyCode == 53, modifiers.isEmpty,
           attachedSheet == nil, NSApp.modalWindow == nil {
            performClose(nil)
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.type == .keyDown, let ed = editor, ed.handleKeyEquivalent(e) { return true }
        return super.performKeyEquivalent(with: e)
    }
}

// MARK: - Editor controller

@MainActor
final class AnnoEditorController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    // Document state
    private(set) var doc: AnnoDoc
    private(set) var sourceURL: URL?
    private var projectURL: URL?
    let cache = AnnoEffectCache()
    private var undoStack: [AnnoDoc] = []
    private var redoStack: [AnnoDoc] = []
    private var lastCoalesce: (String, Date)?

    // Tool state
    private(set) var tool: AnnoTool = .arrow
    private(set) var selectedID: UUID?
    private(set) var colorHex: String = "#FF3B30"
    private var widths: [AnnoKind: CGFloat] = [:]
    private var styles: [AnnoKind: Int] = [:]
    private var fontSize: CGFloat = 28
    private(set) var cropAspect = 0
    private var forcedNextCounter: Int?

    // Views
    private var scrollView: NSScrollView!
    private(set) var canvas: AnnoCanvasView!
    private var sidebar: AnnoBackgroundPanel!
    private var topBar: NSView?
    private var toolStrip: AnnoToolStrip!
    private var cropButton: AnnoPillButton!
    private var bgButton: AnnoPillButton!
    private var colorPill: AnnoPillButton!
    private var sizePill: AnnoPillButton!
    private var stylePill: AnnoPillButton!
    private var cropRatioPill: AnnoPillButton!
    private var cropControls: [AnnoPillButton] = []
    private var zoomPill: AnnoPillButton?
    private var palettePopover: NSPopover?

    var selectedItem: AnnoItem? { selectedID.flatMap { item($0) } }
    func item(_ id: UUID) -> AnnoItem? { doc.items.first { $0.id == id } }

    var nextCounterNumber: Int {
        if let f = forcedNextCounter { return f }
        return (doc.items.filter { $0.kind == .counter }.map(\.number).max() ?? 0) + 1
    }

    init(doc: AnnoDoc, sourceURL: URL?, projectURL: URL?) {
        self.doc = doc
        self.sourceURL = sourceURL
        self.projectURL = projectURL
        let d = UserDefaults.standard
        if let c = d.string(forKey: AnnoDefaults.lastColorKey), !c.isEmpty { colorHex = c }
        if let t = d.string(forKey: AnnoDefaults.lastToolKey).flatMap(AnnoTool.init(rawValue:)), t != .crop { tool = t }

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = min(max(doc.baseSize.width + 120, 1000), screen.width * 0.9)
        let h = min(max(doc.baseSize.height + 160, 640), screen.height * 0.9)
        let win = AnnoWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
        win.minSize = NSSize(width: 980, height: 600)
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed
        super.init(window: win)
        win.editor = self
        win.delegate = self
        buildUI()
        updateTitle()
        win.contentMinSize = NSSize(width: 980, height: 560)
        win.setContentSize(NSSize(width: w, height: h))
        win.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: UI construction

    private func buildUI() {
        guard let win = window else { return }
        // An empty unified toolbar gives the tall titlebar; our own bar lives inside it.
        let toolbar = NSToolbar(identifier: "LenscapAnnotateBarV2")
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        win.toolbar = toolbar
        win.toolbarStyle = .unified
        win.titleVisibility = .hidden
        win.level = AnnoSettings.alwaysOnTop ? .floating : .normal

        canvas = AnnoCanvasView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        canvas.editor = self

        scrollView = NSScrollView()
        scrollView.contentView = AnnoCenteringClipView()
        scrollView.documentView = canvas
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 16
        scrollView.drawsBackground = true
        scrollView.backgroundColor = AnnoChromeColors.canvas
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        NotificationCenter.default.addObserver(self, selector: #selector(magnificationChanged),
                                               name: NSScrollView.didEndLiveMagnifyNotification, object: scrollView)

        sidebar = AnnoBackgroundPanel(editor: self)
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.isHidden = true

        // Bottom bar: zoom · Drag Me · rotate / share / pin / copy / upload
        let bottom = NSVisualEffectView()
        bottom.material = .titlebar
        bottom.blendingMode = .withinWindow
        bottom.translatesAutoresizingMaskIntoConstraints = false
        let sep = NSBox(); sep.boxType = .separator; sep.translatesAutoresizingMaskIntoConstraints = false
        bottom.addSubview(sep)

        let zp = AnnoPillButton(kind: .pill, text: "100%", chevron: true, tip: "Zoom")
        zp.minWidth = 64
        zp.menuProvider = { [weak self] in self?.zoomMenu() }
        zoomPill = zp
        let drag = AnnoDragView(frame: NSRect(x: 0, y: 0, width: 112, height: 26))
        drag.editor = self
        let rotate = AnnoPillButton(kind: .round, symbol: "rotate.left", tip: "Rotate, flip or resize")
        rotate.menuProvider = { [weak self] in self?.transformMenu() }
        let share = AnnoPillButton(kind: .round, symbol: "square.and.arrow.up", tip: "Share", target: self, action: #selector(shareAction(_:)))
        let pin = AnnoPillButton(kind: .round, symbol: "pin.fill", tip: "Pin to Screen (⇧⌘P)", target: self, action: #selector(pinAction))
        let copy = AnnoPillButton(kind: .round, symbol: "doc.on.doc.fill", tip: "Copy (⌘C)", target: self, action: #selector(copyAction))
        let upload = AnnoPillButton(kind: .round, symbol: "icloud.and.arrow.up.fill", tip: "Upload & copy link", target: self, action: #selector(uploadAction))
        let right = NSStackView(views: [rotate, share, pin, copy, upload])
        right.spacing = 8
        right.translatesAutoresizingMaskIntoConstraints = false
        [zp, drag, right].forEach(bottom.addSubview)

        guard let content = win.contentView else { return }
        content.addSubview(sidebar)
        content.addSubview(scrollView)
        content.addSubview(bottom)
        let sideWidth = sidebar.widthAnchor.constraint(equalToConstant: AnnoBackgroundPanel.width)
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            sideWidth,
            scrollView.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 420),
            scrollView.widthAnchor.constraint(greaterThanOrEqualToConstant: 560),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bottom.heightAnchor.constraint(equalToConstant: 46),
            sep.topAnchor.constraint(equalTo: bottom.topAnchor),
            sep.leadingAnchor.constraint(equalTo: bottom.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: bottom.trailingAnchor),
            zp.leadingAnchor.constraint(equalTo: bottom.leadingAnchor, constant: 12),
            zp.centerYAnchor.constraint(equalTo: bottom.centerYAnchor),
            drag.centerXAnchor.constraint(equalTo: bottom.centerXAnchor),
            drag.centerYAnchor.constraint(equalTo: bottom.centerYAnchor),
            right.trailingAnchor.constraint(equalTo: bottom.trailingAnchor, constant: -12),
            right.centerYAnchor.constraint(equalTo: bottom.centerYAnchor),
        ])
        sidebar.onVisibilityChange = { [weak sideWidth] visible in sideWidth?.constant = visible ? AnnoBackgroundPanel.width : 0 }
        sideWidth.constant = 0
        buildTopBar(in: win)
        canvas.relayout()
        refreshBar()
        sidebar.sync()
        if AnnoSettings.rememberBackground, UserDefaults.standard.bool(forKey: AnnoSettings.sidebarOpenKey) {
            sidebar.isHidden = false
            sidebar.onVisibilityChange?(true)
        }
    }

    func didPresent() {
        window?.makeFirstResponder(canvas)
        DispatchQueue.main.async { [weak self] in self?.zoomToFit(capAtOne: true) }
        if tool == .crop { canvas.beginCrop() }
    }

    private func updateTitle() {
        let name = sourceURL?.lastPathComponent ?? projectURL?.lastPathComponent ?? "Annotate"
        window?.title = name
        window?.representedURL = sourceURL ?? projectURL
    }

    // MARK: Top bar

    private func buildTopBar(in win: NSWindow) {
        guard let titlebar = win.standardWindowButton(.closeButton)?.superview else { return }
        let bar = AnnoPassthroughView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        titlebar.addSubview(bar)
        let close = win.standardWindowButton(.closeButton)!
        let zoomBtn = win.standardWindowButton(.zoomButton)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: (zoomBtn ?? close).trailingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: titlebar.trailingAnchor, constant: -12),
            bar.centerYAnchor.constraint(equalTo: close.centerYAnchor),
            bar.heightAnchor.constraint(equalToConstant: 30),
        ])
        topBar = bar

        let crop = AnnoPillButton(kind: .pill, symbol: "crop", tip: "Crop (C)", target: self, action: #selector(cropAction))
        let addImg = AnnoPillButton(kind: .pill, symbol: "photo.badge.plus", tip: "Add image / combine")
        addImg.menuProvider = { [weak self] in self?.addImageMenu() }
        let bg = AnnoPillButton(kind: .pill, symbol: "photo.on.rectangle.angled", tip: "Background tool (⇧⌘B)", target: self, action: #selector(toggleSidebar))
        cropButton = crop; bgButton = bg
        let strip = AnnoToolStrip()
        strip.onPick = { [weak self] t in self?.setTool(t) }
        toolStrip = strip

        let color = AnnoPillButton(kind: .pill, chevron: true, tip: "Colour")
        color.target = self; color.action = #selector(showPalette(_:))
        colorPill = color
        let size = AnnoPillButton(kind: .pill, chevron: true, tip: "Stroke / size")
        size.menuProvider = { [weak self] in self?.sizeMenu() }
        sizePill = size
        let style = AnnoPillButton(kind: .pill, chevron: true, tip: "Style")
        style.menuProvider = { [weak self] in self?.styleMenu() }
        stylePill = style
        let ratio = AnnoPillButton(kind: .pill, text: "Freeform", chevron: true, tip: "Aspect ratio")
        ratio.menuProvider = { [weak self] in self?.cropRatioMenu() }
        cropRatioPill = ratio
        let cancel = AnnoPillButton(kind: .secondary, text: "Cancel", target: self, action: #selector(cancelCropAction))
        let apply = AnnoPillButton(kind: .accent, text: "Apply", target: self, action: #selector(applyCropAction))
        cropControls = [ratio, cancel, apply]

        let saveAs = AnnoPillButton(kind: .secondary, text: "Save as…", tip: "Save as (⇧⌘S)", target: self, action: #selector(saveAsAction))
        let done = AnnoPillButton(kind: .accent, text: "Done", tip: "Save and close", target: self, action: #selector(doneAction))
        done.minWidth = 58

        let left = NSStackView(views: [crop, addImg, bg])
        left.spacing = 6
        let opts = NSStackView(views: [color, size, style, ratio, cancel, apply])
        opts.spacing = 6
        let trailing = NSStackView(views: [saveAs, done])
        trailing.spacing = 8
        let main = NSStackView(views: [left, strip, opts])
        main.spacing = 10
        for s in [left, opts, trailing, main] { s.translatesAutoresizingMaskIntoConstraints = false; s.alignment = .centerY }
        bar.addSubview(main)
        bar.addSubview(trailing)
        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            main.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            trailing.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            main.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -10),
            strip.heightAnchor.constraint(equalToConstant: 30),
        ])
        for v in [crop, addImg, bg] { v.widthAnchor.constraint(equalToConstant: 32).isActive = true }
    }

    private func menuItem(_ title: String, _ symbol: String?, _ action: Selector, tag: Int = 0, on: Bool = false, image: NSImage? = nil) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: action, keyEquivalent: "")
        mi.target = self
        mi.tag = tag
        mi.state = on ? .on : .off
        if let image { mi.image = image } else if let symbol { mi.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return mi
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(showInFinder) { return sourceURL != nil || projectURL != nil }
        return true
    }

    private func zoomMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(menuItem("Zoom In", "plus.magnifyingglass", #selector(zoomInAction)))
        m.addItem(menuItem("Zoom Out", "minus.magnifyingglass", #selector(zoomOutAction)))
        m.addItem(.separator())
        for z in [25, 50, 75, 100, 150, 200, 400] {
            m.addItem(menuItem("\(z)%", nil, #selector(zoomLevelPicked(_:)), tag: z, on: Int((scrollView.magnification * 100).rounded()) == z))
        }
        m.addItem(.separator())
        m.addItem(menuItem("Zoom to Fit", "arrow.up.left.and.down.right.magnifyingglass", #selector(zoomFitAction)))
        return m
    }
    @objc private func zoomLevelPicked(_ mi: NSMenuItem) {
        scrollView.magnification = CGFloat(mi.tag) / 100
        updateZoomLabel()
    }

    private func transformMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(menuItem("Rotate Left", "rotate.left", #selector(rotateLeft)))
        m.addItem(menuItem("Rotate Right", "rotate.right", #selector(rotateRight)))
        m.addItem(menuItem("Flip Horizontally", "arrow.left.and.right.righttriangle.left.righttriangle.right", #selector(flipH)))
        m.addItem(menuItem("Flip Vertically", "arrow.up.and.down.righttriangle.up.righttriangle.down", #selector(flipV)))
        m.addItem(.separator())
        m.addItem(menuItem("Crop…", "crop", #selector(cropAction)))
        m.addItem(menuItem("Resize Image…", "arrow.up.left.and.arrow.down.right", #selector(resizeImage)))
        return m
    }

    private func addImageMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(menuItem("Add Image from File…", "photo.badge.plus", #selector(addImageFromFile)))
        m.addItem(menuItem("Paste Image", "doc.on.clipboard", #selector(pasteAction)))
        m.addItem(.separator())
        m.addItem(menuItem("Save Editable Project…", "doc.badge.plus", #selector(saveProjectAction)))
        m.addItem(menuItem("Open Project…", "folder", #selector(openProjectAction)))
        m.addItem(menuItem("Show in Finder", "folder.badge.gearshape", #selector(showInFinder)))
        let tip = NSMenuItem(title: "Tip: drop images onto the canvas to combine them", action: nil, keyEquivalent: "")
        tip.isEnabled = false
        m.addItem(.separator())
        m.addItem(tip)
        return m
    }

    @objc private func shareAction(_ sender: NSView) {
        guard let url = exportTempFile() else { return }
        NSSharingServicePicker(items: [url]).show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    @objc private func uploadAction() {
        guard let url = exportTempFile() else { return }
        Hub.upload(url, nil)
    }

    @objc private func doneAction() {
        canvas.endTextEditing()
        if window?.isDocumentEdited == true || sourceURL == nil { save() }
        window?.isDocumentEdited = false
        window?.close()
    }

    // MARK: Tools & options

    func setTool(_ t: AnnoTool) {
        canvas.endTextEditing()
        let wasCrop = tool == .crop
        tool = t
        if t != .crop { UserDefaults.standard.set(t.rawValue, forKey: AnnoDefaults.lastToolKey) }
        if t == .crop { selectedID = nil; canvas.beginCrop() }
        else if wasCrop { canvas.cropRect = nil }
        if let s = selectedItem, t != .select, s.kind != t.kind { selectedID = nil }
        refreshBar()
        canvas.needsDisplay = true
        window?.makeFirstResponder(canvas)
    }

    func select(_ id: UUID?) {
        guard selectedID != id else { return }
        selectedID = id
        selectionChanged()
    }

    func selectionChanged() {
        refreshBar()
        canvas.needsDisplay = true
    }

    private var contextKind: AnnoKind? { selectedItem?.kind ?? tool.kind }

    func newItem(kind: AnnoKind) -> AnnoItem {
        var it = AnnoItem(kind: kind)
        it.color = colorHex
        it.width = widths[kind] ?? kind.defaultWidth
        it.style = styles[kind] ?? 0
        it.fontSize = fontSize
        return it
    }

    private static let textSizes: [CGFloat] = [12, 14, 16, 18, 20, 24, 28, 32, 40, 48, 56, 64, 80, 96, 128]
    private static func widthSteps(_ k: AnnoKind) -> [CGFloat] {
        switch k {
        case .highlighter: return [8, 12, 16, 22, 28, 36, 48, 60]
        case .counter: return [2, 3, 4, 5, 6, 8, 10, 13, 16]
        case .blur, .pixelate: return [2, 4, 6, 8, 10, 14, 20]
        default: return [1, 2, 3, 4, 5, 6, 8, 10, 12, 16, 20, 25, 30]
        }
    }

    /// Sync tool highlight, colour dot and the size / style pills with the current tool or selection.
    func refreshBar() {
        guard toolStrip != nil else { return }
        let cropping = tool == .crop
        toolStrip.select(tool)
        cropButton.isOn = cropping
        bgButton.isOn = !sidebar.isHidden
        cropControls.forEach { $0.isHidden = !cropping }
        cropRatioPill.text = AnnoAspect.cropOptions[max(0, min(AnnoAspect.cropOptions.count - 1, cropAspect))].0
        let kind = contextKind
        let item = selectedItem
        let hex = item.map { $0.kind.usesColor ? $0.color : colorHex } ?? colorHex
        colorPill.customImage = AnnoDraw.colorDot(hex)
        colorPill.isHidden = cropping || (kind != nil && !kind!.usesColor)
        if let k = kind, !cropping, k == .text {
            sizePill.customImage = nil
            sizePill.text = "\(Int(item?.fontSize ?? fontSize)) pt"
            sizePill.isHidden = false
        } else if let k = kind, !cropping, k.usesWidth {
            sizePill.text = nil
            let w = item?.width ?? widths[k] ?? k.defaultWidth
            let wr = k.widthRange
            let norm = 1 + 9 * (w - wr.lowerBound) / max(1, wr.upperBound - wr.lowerBound)
            sizePill.customImage = AnnoDraw.strokePreview(width: k == .highlighter || k == .blur || k == .pixelate || k == .counter ? norm : w, color: .labelColor)
            sizePill.isHidden = false
        } else {
            sizePill.isHidden = true
        }
        stylePill.isHidden = true
        stylePill.glyph = nil; stylePill.symbolName = nil; stylePill.customImage = nil; stylePill.text = nil
        if let k = kind, !cropping {
            let st = item?.style ?? styles[k] ?? 0
            switch k {
            case .arrow: stylePill.customImage = AnnoDraw.arrowStyleIcon(st, color: .labelColor); stylePill.isHidden = false
            case .text: stylePill.glyph = "Aa"; stylePill.isHidden = false
            case .blur: stylePill.text = st == 1 ? "Secure" : "Smooth"; stylePill.isHidden = false
            case .spotlight: stylePill.symbolName = st == 1 ? "circle.dashed" : "square.dashed"; stylePill.isHidden = false
            case .counter: stylePill.text = "#\(item?.number ?? nextCounterNumber)"; stylePill.isHidden = false
            default: break
            }
        }
    }

    private func sizeMenu() -> NSMenu? {
        guard let k = contextKind else { return nil }
        let m = NSMenu()
        if k == .text {
            let cur = selectedItem?.fontSize ?? fontSize
            for s in Self.textSizes {
                m.addItem(menuItem("\(Int(s)) pt", nil, #selector(fontSizePicked(_:)), tag: Int(s), on: Int(cur) == Int(s)))
            }
            return m
        }
        let cur = selectedItem?.width ?? widths[k] ?? k.defaultWidth
        let header = NSMenuItem(title: k.widthLabel, action: nil, keyEquivalent: ""); header.isEnabled = false
        m.addItem(header)
        for w in Self.widthSteps(k) {
            let preview = AnnoDraw.wideStrokePreview(width: k == .highlighter ? w / 3 : w, color: .labelColor)
            m.addItem(menuItem("\(Int(w))", nil, #selector(widthPicked(_:)), tag: Int(w), on: abs(cur - w) < 0.5, image: preview))
        }
        return m
    }

    private func styleMenu() -> NSMenu? {
        guard let k = contextKind else { return nil }
        let m = NSMenu()
        let st = selectedItem?.style ?? styles[k] ?? 0
        switch k {
        case .arrow:
            for (i, n) in ["Classic", "Open", "Tapered", "Curved"].enumerated() {
                m.addItem(menuItem(n, nil, #selector(stylePicked(_:)), tag: i, on: st == i, image: AnnoDraw.arrowStyleIcon(i, color: .labelColor)))
            }
            let inv = menuItem("Hold ⌥ to reverse direction", nil, #selector(noop)); inv.isEnabled = false
            m.addItem(.separator()); m.addItem(inv)
        case .text:
            for (i, n) in AnnoText.styleNames.enumerated() { m.addItem(menuItem(n, nil, #selector(stylePicked(_:)), tag: i, on: st == i)) }
        case .blur:
            m.addItem(menuItem("Smooth", "drop.halffull", #selector(stylePicked(_:)), tag: 0, on: st == 0))
            m.addItem(menuItem("Secure", "lock.fill", #selector(stylePicked(_:)), tag: 1, on: st == 1))
        case .spotlight:
            m.addItem(menuItem("Rectangle", "square.dashed", #selector(stylePicked(_:)), tag: 0, on: st == 0))
            m.addItem(menuItem("Ellipse", "circle.dashed", #selector(stylePicked(_:)), tag: 1, on: st == 1))
        case .counter:
            let cur = selectedItem?.number ?? nextCounterNumber
            let header = NSMenuItem(title: selectedItem != nil ? "Number" : "Next number", action: nil, keyEquivalent: ""); header.isEnabled = false
            m.addItem(header)
            for n in 1...12 { m.addItem(menuItem("\(n)", nil, #selector(counterPicked(_:)), tag: n, on: cur == n)) }
        default: return nil
        }
        return m
    }

    private func cropRatioMenu() -> NSMenu {
        let m = NSMenu()
        for (i, o) in AnnoAspect.cropOptions.enumerated() { m.addItem(menuItem(o.0, nil, #selector(cropRatioPicked(_:)), tag: i, on: i == cropAspect)) }
        return m
    }

    @objc private func noop() {}

    private func updateSelected(key: String, kinds: Set<AnnoKind>? = nil, _ f: (inout AnnoItem) -> Void) {
        guard var it = selectedItem, kinds == nil || kinds!.contains(it.kind) else { return }
        pushUndo(coalesce: "\(key)-\(it.id)")
        f(&it)
        replaceItem(it)
        canvas.refreshTextStyle()
    }

    @objc private func widthPicked(_ mi: NSMenuItem) {
        guard let kind = contextKind else { return }
        let v = CGFloat(mi.tag)
        widths[kind] = v
        updateSelected(key: "width") { $0.width = v }
        refreshBar()
    }
    @objc private func fontSizePicked(_ mi: NSMenuItem) {
        let v = CGFloat(mi.tag)
        fontSize = v
        updateSelected(key: "fsize", kinds: [.text]) { $0.fontSize = v }
        refreshBar()
    }
    @objc private func stylePicked(_ mi: NSMenuItem) {
        guard let kind = contextKind else { return }
        let st = mi.tag
        styles[kind] = st
        updateSelected(key: "style", kinds: [kind]) {
            $0.style = st
            if $0.kind == .arrow, st == 3, $0.control == nil { $0.control = AnnoGeo.defaultControl($0.p1, $0.p2) }
        }
        refreshBar()
    }
    @objc private func counterPicked(_ mi: NSMenuItem) {
        if selectedItem?.kind == .counter { updateSelected(key: "num", kinds: [.counter]) { $0.number = mi.tag } }
        else { forcedNextCounter = mi.tag }
        refreshBar()
    }
    @objc private func cropRatioPicked(_ mi: NSMenuItem) {
        cropAspect = mi.tag
        canvas.applyCropRatioChange()
        refreshBar()
    }
    @objc private func applyCropAction() { applyCrop() }
    @objc private func cancelCropAction() { cancelCrop() }
    @objc private func deleteAction() { deleteSelected() }

    @objc private func bringToFront() {
        guard let id = selectedID, let i = doc.items.firstIndex(where: { $0.id == id }) else { return }
        pushUndo()
        let it = doc.items.remove(at: i)
        doc.items.append(it)
        docChanged()
    }

    // MARK: Colour

    @objc private func showPalette(_ sender: NSButton) {
        if let p = palettePopover, p.isShown { p.close(); return }
        let vc = AnnoPaletteController(editor: self)
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = vc
        p.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        palettePopover = p
    }

    func setColor(_ hex: String) {
        colorHex = hex
        UserDefaults.standard.set(hex, forKey: AnnoDefaults.lastColorKey)
        refreshBar()
        if let it = selectedItem, it.kind.usesColor {
            updateSelected(key: "color") { $0.color = hex }
        }
        (palettePopover?.contentViewController as? AnnoPaletteController)?.reload()
    }

    @objc func colorPanelChanged(_ sender: NSColorPanel) {
        setColor(sender.color.hexString)
    }

    private var colorPanelLinked = false

    func openColorPanel() {
        colorPanelLinked = true
        let panel = NSColorPanel.shared
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        panel.showsAlpha = true
        panel.color = NSColor(hex: colorHex)
        panel.orderFront(nil)
    }

    func sampleScreenColor() {
        palettePopover?.close()
        NSColorSampler().show { [weak self] c in
            guard let c else { return }
            let hex = c.hexString
            DispatchQueue.main.async { self?.setColor(hex) }
        }
    }

    // MARK: Model mutation

    func pushUndo(coalesce: String? = nil) {
        if let k = coalesce, let l = lastCoalesce, l.0 == k, Date().timeIntervalSince(l.1) < 1.2 {
            lastCoalesce = (k, Date())
            return
        }
        lastCoalesce = coalesce.map { ($0, Date()) }
        undoStack.append(doc)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        window?.isDocumentEdited = true
    }

    func addItem(_ it: AnnoItem) {
        pushUndo()
        doc.items.append(it)
        if it.kind == .counter, forcedNextCounter != nil { forcedNextCounter = it.number + 1 }
        selectedID = it.id
        docChanged()
    }

    /// Replace an item in place without recording undo (callers push undo first).
    func replaceItem(_ it: AnnoItem) {
        guard let i = doc.items.firstIndex(where: { $0.id == it.id }) else { return }
        doc.items[i] = it
        window?.isDocumentEdited = true
        if it.kind == .image { canvas.relayout() } else { canvas.needsDisplay = true }
    }

    func removeItem(_ id: UUID) {
        doc.items.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
        docChanged()
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        canvas.endTextEditing()
        guard item(id) != nil else { return }
        pushUndo()
        removeItem(id)
    }

    private func docChanged() {
        if let id = selectedID, item(id) == nil { selectedID = nil }
        canvas.relayout()
        refreshBar()
        sidebar.sync()
    }

    @objc func undoAction() { undo() }
    @objc func redoAction() { redo() }

    func undo() {
        canvas.endTextEditing()
        guard let prev = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(doc)
        doc = prev
        lastCoalesce = nil
        docChanged()
    }

    func redo() {
        canvas.endTextEditing()
        guard let next = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(doc)
        doc = next
        lastCoalesce = nil
        docChanged()
    }

    func updateBackground(coalesce: String?, _ change: (inout AnnoBackground) -> Void) {
        pushUndo(coalesce: coalesce)
        change(&doc.background)
        AnnoDefaults.lastBackground = doc.background
        docChanged()
        if doc.background.enabled { DispatchQueue.main.async { [weak self] in self?.zoomToFit(capAtOne: true) } }
    }

    var background: AnnoBackground { doc.background }

    func addImageAnnotation(_ img: NSImage, center: CGPoint) {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil), let data = Output.pngData(cg) else { return }
        var size = img.size
        if size.width < 1 || size.height < 1 { size = CGSize(width: cg.width, height: cg.height) }
        let maxW = doc.baseSize.width * 0.8, maxH = doc.baseSize.height * 0.8
        let k = min(1, maxW / size.width, maxH / size.height)
        size = CGSize(width: size.width * k, height: size.height * k)
        var it = AnnoItem(kind: .image)
        it.imageData = data
        it.p1 = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        it.p2 = CGPoint(x: center.x + size.width / 2, y: center.y + size.height / 2)
        canvas.endTextEditing()
        addItem(it)
        if tool != .select { setTool(.select); selectedID = it.id; selectionChanged() }
    }

    // MARK: Image transforms

    @objc private func rotateRight() { transformBase(0) }
    @objc private func rotateLeft() { transformBase(1) }
    @objc private func flipH() { transformBase(2) }
    @objc private func flipV() { transformBase(3) }
    @objc private func cropAction() { setTool(.crop) }

    private func transformBase(_ op: Int) {
        canvas.endTextEditing()
        if tool == .crop { setTool(.select) }
        let base = doc.base
        let pw = base.width, ph = base.height
        let W = doc.baseSize.width, H = doc.baseSize.height
        let rotate = op < 2
        guard let ctx = ImageUtil.context(width: rotate ? ph : pw, height: rotate ? pw : ph) else { return }
        let t: CGAffineTransform
        switch op {
        case 0:
            ctx.translateBy(x: 0, y: CGFloat(pw)); ctx.rotate(by: -.pi / 2)
            t = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: H, ty: 0)
        case 1:
            ctx.translateBy(x: CGFloat(ph), y: 0); ctx.rotate(by: .pi / 2)
            t = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: W)
        case 2:
            ctx.translateBy(x: CGFloat(pw), y: 0); ctx.scaleBy(x: -1, y: 1)
            t = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: W, ty: 0)
        default:
            ctx.translateBy(x: 0, y: CGFloat(ph)); ctx.scaleBy(x: 1, y: -1)
            t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: H)
        }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: pw, height: ph))
        guard let newBase = ctx.makeImage() else { return }
        pushUndo()
        doc.items = doc.items.map { mapItem($0, t) }
        doc.base = newBase
        doc.baseSize = rotate ? CGSize(width: H, height: W) : CGSize(width: W, height: H)
        doc.baseID = UUID()
        docChanged()
    }

    private func mapItem(_ it: AnnoItem, _ t: CGAffineTransform) -> AnnoItem {
        var m = it
        if it.kind == .text {
            let f = AnnoText.frame(it)
            let c = CGPoint(x: f.midX, y: f.midY).applying(t)
            m.p1 = CGPoint(x: c.x - f.width / 2, y: c.y - f.height / 2)
            m.p2 = m.p1
        } else if it.kind == .image {
            let r = it.rect.applying(t)
            let c = CGPoint(x: r.midX, y: r.midY)
            let w = it.rect.width, h = it.rect.height
            m.p1 = CGPoint(x: c.x - w / 2, y: c.y - h / 2)
            m.p2 = CGPoint(x: c.x + w / 2, y: c.y + h / 2)
        } else {
            m.apply(t)
        }
        return m
    }

    func applyCrop() {
        guard let r = canvas.cropRect else { setTool(.select); return }
        let s = doc.pixelScale
        let full = CGRect(x: 0, y: 0, width: doc.base.width, height: doc.base.height)
        let px = CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s).integral.intersection(full)
        guard px.width >= 2, px.height >= 2 else { NSSound.beep(); return }
        if px == full { cancelCrop(); return }
        guard let cropped = doc.base.cropping(to: px) else { return }
        pushUndo()
        let ox = px.minX / s, oy = px.minY / s
        doc.items = doc.items.map { var m = $0; m.translate(-ox, -oy); return m }
        doc.base = cropped
        doc.baseSize = CGSize(width: px.width / s, height: px.height / s)
        doc.baseID = UUID()
        canvas.cropRect = nil
        setTool(.select)
        docChanged()
        DispatchQueue.main.async { [weak self] in self?.zoomToFit(capAtOne: true) }
    }

    func cancelCrop() {
        canvas.cropRect = nil
        setTool(.select)
    }

    @objc private func resizeImage() {
        canvas.endTextEditing()
        let pw = doc.base.width, ph = doc.base.height
        let helper = AnnoResizeHelper(width: pw, height: ph)
        let alert = NSAlert()
        alert.messageText = "Resize Image"
        alert.informativeText = "Current size: \(pw) × \(ph) pixels. Annotations scale with the image."
        alert.accessoryView = helper.view
        alert.addButton(withTitle: "Resize")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = helper.wField
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let nw = max(1, helper.wField.integerValue), nh = max(1, helper.hField.integerValue)
        guard nw != pw || nh != ph, nw <= 20000, nh <= 20000, let newBase = ImageUtil.resize(doc.base, width: nw, height: nh) else { return }
        let kx = CGFloat(nw) / CGFloat(pw), ky = CGFloat(nh) / CGFloat(ph)
        let k = (kx + ky) / 2
        pushUndo()
        let t = CGAffineTransform(scaleX: kx, y: ky)
        doc.items = doc.items.map {
            var m = $0
            m.apply(t)
            if m.kind != .blur && m.kind != .pixelate { m.width *= k }
            m.fontSize *= k
            return m
        }
        let s = doc.pixelScale
        doc.base = newBase
        doc.baseSize = CGSize(width: CGFloat(nw) / s, height: CGFloat(nh) / s)
        doc.baseID = UUID()
        docChanged()
        zoomToFit(capAtOne: true)
    }

    // MARK: Zoom

    @objc private func magnificationChanged() { updateZoomLabel() }
    @objc private func zoomInAction() { zoom(by: 1.25) }
    @objc private func zoomOutAction() { zoom(by: 0.8) }
    @objc private func zoomFitAction() { zoomToFit(capAtOne: false) }

    func zoom(by k: CGFloat) {
        let v = canvas.visibleRect
        let m = min(scrollView.maxMagnification, max(scrollView.minMagnification, scrollView.magnification * k))
        scrollView.setMagnification(m, centeredAt: CGPoint(x: v.midX, y: v.midY))
        updateZoomLabel()
    }

    func zoomToFit(capAtOne: Bool) {
        guard scrollView != nil else { return }
        let avail = scrollView.contentSize
        let s = canvas.frame.size
        guard s.width > 0, s.height > 0, avail.width > 60, avail.height > 60 else { return }
        var m = min((avail.width - 48) / s.width, (avail.height - 48) / s.height)
        if capAtOne { m = min(m, 1) }
        scrollView.magnification = min(scrollView.maxMagnification, max(scrollView.minMagnification, m))
        updateZoomLabel()
    }

    private func updateZoomLabel() {
        zoomPill?.text = "\(Int((scrollView.magnification * 100).rounded()))%"
    }

    // MARK: Sidebar

    @objc private func toggleSidebar() {
        sidebar.isHidden.toggle()
        sidebar.onVisibilityChange?(!sidebar.isHidden)
        UserDefaults.standard.set(!sidebar.isHidden, forKey: AnnoSettings.sidebarOpenKey)
        refreshBar()
        if !sidebar.isHidden, !doc.background.enabled {
            updateBackground(coalesce: nil) { $0.enabled = true }
        }
        DispatchQueue.main.async { [weak self] in self?.zoomToFit(capAtOne: true) }
    }

    // MARK: Export

    func renderImage() -> CGImage? {
        canvas?.endTextEditing()
        return AnnoRenderer.render(doc: doc, cache: cache)
    }

    private var exportBaseName: String {
        if let s = sourceURL ?? projectURL { return s.deletingPathExtension().lastPathComponent }
        return (Output.fileName(kind: .annotated, ext: "png") as NSString).deletingPathExtension
    }

    func exportTempFile() -> URL? {
        guard let img = renderImage() else { return nil }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LenscapAnnotate", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(exportBaseName + ".png")
        return Output.write(img, to: url) ? url : nil
    }

    @objc func copyAction() {
        guard let img = renderImage() else { return }
        Output.copy(image: img)
        HUD.show("Copied to clipboard", symbol: "doc.on.clipboard")
    }

    @objc func saveAction() { save() }

    func save() {
        guard let img = renderImage() else { return }
        let writable = ["png", "jpg", "jpeg", "tiff", "tif"]
        var url: URL
        var isNew = false
        if let s = sourceURL, writable.contains(s.pathExtension.lowercased()) {
            url = s
        } else {
            url = Output.newURL(kind: .annotated, ext: Prefs.imageExtension, inUserFolder: true)
            isNew = true
        }
        guard Output.write(img, to: url) else {
            HUD.show("Couldn't save image", symbol: "exclamationmark.triangle")
            return
        }
        sourceURL = url
        updateTitle()
        window?.isDocumentEdited = false
        if isNew { Hub.addHistory(CapturedItem(url: url, kind: .annotated, savedToUserFolder: true)) }
        HUD.show("Saved \(url.lastPathComponent)", symbol: "checkmark.circle")
    }

    @objc func saveAsAction() {
        guard let win = window else { return }
        canvas.endTextEditing()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff]
        panel.nameFieldStringValue = exportBaseName + "." + Prefs.imageExtension
        panel.directoryURL = sourceURL?.deletingLastPathComponent() ?? Prefs.saveDirectory
        panel.isExtensionHidden = false
        panel.beginSheetModal(for: win) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self, let img = self.renderImage() else { return }
            if Output.write(img, to: url) {
                self.sourceURL = url
                self.updateTitle()
                self.window?.isDocumentEdited = false
                HUD.show("Saved \(url.lastPathComponent)", symbol: "checkmark.circle")
            } else {
                HUD.show("Couldn't save image", symbol: "exclamationmark.triangle")
            }
        }
    }

    @objc func pinAction() {
        guard let img = renderImage() else { return }
        let layout = AnnoLayout.compute(doc: doc)
        Hub.pin(NSImage(cgImage: img, size: layout.outerSize))
    }

    @objc func saveProjectAction() {
        guard let win = window else { return }
        canvas.endTextEditing()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [AnnoDefaults.projectType]
        panel.nameFieldStringValue = exportBaseName + ".lenscap"
        panel.directoryURL = projectURL?.deletingLastPathComponent() ?? Prefs.saveDirectory
        panel.beginSheetModal(for: win) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            self.writeProject(to: url)
        }
    }

    private func writeProject(to url: URL) {
        guard let png = Output.pngData(doc.base) else { return }
        let file = AnnoProjectFile(base: png, baseSize: doc.baseSize, items: doc.items, background: doc.background,
                                   sourcePath: sourceURL?.path)
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try enc.encode(file).write(to: url, options: .atomic)
            projectURL = url
            if sourceURL == nil { updateTitle() }
            HUD.show("Project saved", symbol: "checkmark.circle")
        } catch {
            HUD.show("Couldn't save project", symbol: "exclamationmark.triangle")
        }
    }

    @objc func openProjectAction() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [AnnoDefaults.projectType, .json]
        panel.allowsMultipleSelection = false
        guard let win = window else { return }
        panel.beginSheetModal(for: win) { resp in
            guard resp == .OK, let url = panel.url else { return }
            DispatchQueue.main.async { Annotator.openProject(url: url) }
        }
    }

    @objc func pasteAction() { paste() }

    func paste() {
        let pb = NSPasteboard.general
        if let img = NSImage(pasteboard: pb) {
            addImageAnnotation(img, center: canvas.visibleImageCenter())
        } else if let s = pb.string(forType: .string), !s.isEmpty {
            var it = newItem(kind: .text)
            it.text = s
            let c = canvas.visibleImageCenter()
            let f = AnnoText.frame(it)
            it.p1 = CGPoint(x: c.x - f.width / 2, y: c.y - f.height / 2)
            addItem(it)
        } else {
            NSSound.beep()
        }
    }

    @objc private func addImageFromFile() {
        guard let win = window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.beginSheetModal(for: win) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let img = NSImage(contentsOf: url), let self else { return }
            self.addImageAnnotation(img, center: self.canvas.visibleImageCenter())
        }
    }

    @objc private func showInFinder() {
        if let u = sourceURL ?? projectURL { NSWorkspace.shared.activateFileViewerSelecting([u]) }
    }

    // MARK: Keyboard

    func handleKeyEquivalent(_ e: NSEvent) -> Bool {
        let f = e.modifierFlags.intersection([.command, .shift, .option, .control])
        guard f.contains(.command) else { return false }
        let ch = (e.charactersIgnoringModifiers ?? "").lowercased()
        if let tv = window?.firstResponder as? NSTextView {
            if f == .command {
                switch ch {
                case "c": tv.copy(nil); return true
                case "v": tv.paste(nil); return true
                case "x": tv.cut(nil); return true
                case "a": tv.selectAll(nil); return true
                case "z": tv.undoManager?.undo(); return true
                default: break
                }
            } else if f == [.command, .shift], ch == "z" {
                tv.undoManager?.redo(); return true
            }
        }
        if f == .command {
            switch ch {
            case "z": undo()
            case "s": save()
            case "c": copyAction()
            case "v": paste()
            case "w": window?.performClose(nil)
            case "=", "+": zoom(by: 1.25)
            case "-": zoom(by: 0.8)
            case "0": zoomToFit(capAtOne: false)
            case "1": scrollView.magnification = 1; updateZoomLabel()
            case "o": openProjectAction()
            case "a": if tool != .select { setTool(.select) }
            default: return false
            }
            return true
        }
        if f == [.command, .shift] {
            switch ch {
            case "z": redo()
            case "s": saveAsAction()
            case "=", "+": zoom(by: 1.25)
            case "p": pinAction()
            case "b": toggleSidebar()
            default: return false
            }
            return true
        }
        if f == [.command, .option], ch == "s" { saveProjectAction(); return true }
        return false
    }

    // MARK: Window delegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.endTextEditing()
        guard sender.isDocumentEdited else { return true }
        let a = NSAlert()
        a.messageText = "Save changes to this image?"
        a.informativeText = "Your annotations will be lost if you don't save them."
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Don't Save")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: save(); return !sender.isDocumentEdited
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        palettePopover?.close()
        if NSColorPanel.sharedColorPanelExists, colorPanelLinked {
            NSColorPanel.shared.setTarget(nil)
            NSColorPanel.shared.setAction(nil)
        }
        NotificationCenter.default.removeObserver(self)
        Annotator.closed(self)
        let closing = window
        DispatchQueue.main.async { AnnoPublic.updateActivationPolicy(closing: closing) }
    }
}

// MARK: - Resize dialog helper

@MainActor
final class AnnoResizeHelper: NSObject, NSTextFieldDelegate {
    let view: NSView
    let wField: NSTextField
    let hField: NSTextField
    private let lock: NSButton
    private let ratio: CGFloat

    init(width: Int, height: Int) {
        ratio = CGFloat(width) / CGFloat(max(1, height))
        wField = NSTextField(string: "\(width)")
        hField = NSTextField(string: "\(height)")
        lock = NSButton(checkboxWithTitle: "Keep aspect ratio", target: nil, action: nil)
        lock.state = .on
        view = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
        super.init()
        for f in [wField, hField] {
            f.delegate = self
            f.alignment = .right
            f.formatter = { let n = NumberFormatter(); n.allowsFloats = false; n.minimum = 1; n.maximum = 20000; return n }()
        }
        let x = NSTextField(labelWithString: "×")
        let px = NSTextField(labelWithString: "px")
        wField.frame = NSRect(x: 0, y: 30, width: 90, height: 22)
        x.frame = NSRect(x: 96, y: 32, width: 14, height: 18)
        hField.frame = NSRect(x: 112, y: 30, width: 90, height: 22)
        px.frame = NSRect(x: 208, y: 32, width: 30, height: 18)
        lock.frame = NSRect(x: 0, y: 2, width: 200, height: 20)
        [wField, x, hField, px, lock].forEach(view.addSubview)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard lock.state == .on, let f = obj.object as? NSTextField else { return }
        let v = CGFloat(Int(f.stringValue) ?? 0)
        guard v > 0 else { return }
        if f === wField { hField.stringValue = "\(max(1, Int((v / ratio).rounded())))" }
        else { wField.stringValue = "\(max(1, Int((v * ratio).rounded())))" }
    }
}
