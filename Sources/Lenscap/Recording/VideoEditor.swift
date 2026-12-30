import AppKit
import AVFoundation
import UniformTypeIdentifiers

// MARK: - Public entry point

@MainActor
enum VideoEditor {
    private static var controllers: [VEEditorController] = []

    static func open(url: URL) {
        if let c = controllers.first(where: { $0.url == url }) {
            NSApp.activate(ignoringOtherApps: true); c.window?.makeKeyAndOrderFront(nil); return
        }
        Task {
            do {
                let info = try await VESourceInfo.load(url: url)
                let c = VEEditorController(info: info)
                controllers.append(c)
                NSApp.activate(ignoringOtherApps: true)
                c.showWindow(nil)
                c.window?.makeKeyAndOrderFront(nil)
                c.didPresent()
            } catch {
                HUD.show("Couldn't open video", symbol: "exclamationmark.triangle")
            }
        }
    }

    /// Open without activating (used by UI snapshot harnesses).
    static func openForSnapshot(info: VESourceInfo) -> VEEditorController {
        let c = VEEditorController(info: info)
        controllers.append(c)
        c.showWindow(nil)
        c.didPresent()
        return c
    }

    fileprivate static func closed(_ c: VEEditorController) { controllers.removeAll { $0 === c } }
}

// MARK: - Window

final class VEWindow: NSWindow {
    weak var editor: VEEditorController?
    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, !(firstResponder is NSText), let ed = editor {
            let handled = MainActor.assumeIsolated { ed.handleKey(e) }
            if handled { return }
        }
        super.sendEvent(e)
    }
}

/// Preview surface hosting the player layer.
final class VEPreviewView: NSView {
    let playerLayer = AVPlayerLayer()
    var onClick: ((CGPoint) -> Void)?   // normalized point in the rendered frame (0...1, bottom-left origin)
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.085, alpha: 1).cgColor
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        playerLayer.frame = bounds.insetBy(dx: 24, dy: 18)
        CATransaction.commit()
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let vr = playerLayer.videoRect.offsetBy(dx: playerLayer.frame.minX, dy: playerLayer.frame.minY)
        guard vr.width > 0, vr.contains(p) else { return }
        onClick?(CGPoint(x: (p.x - vr.minX) / vr.width, y: (p.y - vr.minY) / vr.height))
    }
}

// MARK: - Controller

@MainActor
final class VEEditorController: NSWindowController, NSWindowDelegate {
    enum Panel: Int, CaseIterable {
        case cursor, zoom, background, audio, effects, trim
        var symbol: String {
            switch self {
            case .cursor: return "cursorarrow.rays"
            case .zoom: return "plus.magnifyingglass"
            case .background: return "photo.on.rectangle"
            case .audio: return "speaker.wave.2"
            case .effects: return "wind"
            case .trim: return "scissors"
            }
        }
        var title: String {
            switch self {
            case .cursor: return "Cursor"; case .zoom: return "Zoom"; case .background: return "Background"
            case .audio: return "Audio"; case .effects: return "Motion Blur"; case .trim: return "Trim"
            }
        }
    }

    let info: VESourceInfo
    var url: URL { info.url }
    private(set) var state: VEEditState
    private var edited: Bool
    private(set) var panel: Panel = .zoom
    private var selectedZoom: UUID?
    private var showMoreGradients = false

    let player = AVPlayer()
    private var item: AVPlayerItem?
    private var timeObserver: Any?
    private var renderer: VERenderer?
    private var rebuildWork: DispatchWorkItem?
    private var saveWork: DispatchWorkItem?
    private var buildGeneration = 0

    // UI
    private var preview: VEPreviewView!
    private(set) var timeline: VETimelineView!
    private var timelineScroll: NSScrollView!
    private var inspectorDoc: VEFlippedView!
    private var inspectorScroll: NSScrollView!
    private var railButtons: [VERailButton] = []
    private var titleLabel: NSTextField!
    private var editedLabel: NSTextField!
    private var timeLabel: NSTextField!
    private var playButton: NSButton!
    private var exportButton: NSButton!
    private var progressOverlay: NSView?
    private var form = VEFormBuilder(width: 236)
    private var menuBoxes: [VEActionBox] = []
    private var chromeBoxes: [VEActionBox] = []
    private var exporting = false

    init(info: VESourceInfo) {
        self.info = info
        let saved = VEEditState.load(for: info.url)
        var st = saved ?? VEEditState()
        if saved == nil {
            st.trimEnd = info.duration
            // Studio Mode recordings start with a polished background, like a fresh project.
            if info.track?.cursorHidden == true { st.bgKind = .gradient; st.bgGradient = 2 }
        }
        state = st
        edited = saved != nil
        let win = VEWindow(contentRect: NSRect(x: 0, y: 0, width: 1220, height: 780),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = NSColor(white: 0.13, alpha: 1)
        win.minSize = NSSize(width: 980, height: 640)
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed
        win.title = info.url.deletingPathExtension().lastPathComponent
        win.representedURL = info.url
        super.init(window: win)
        win.editor = self
        win.delegate = self
        buildUI()
        win.center()
        if Prefs.bool(PrefKey.annoAlwaysOnTop) { win.level = .floating }
    }
    required init?(coder: NSCoder) { fatalError() }

    func didPresent() {
        rebuildPreview(immediate: true)
        loadThumbnails()
        showPanel(panel)
        window?.makeFirstResponder(timeline)
    }

    // MARK: UI construction

    private func chrome(_ fn: @escaping (Any?) -> Void) -> VEActionBox { let b = VEActionBox(fn); chromeBoxes.append(b); return b }

    private func iconButton(_ symbol: String, tip: String, size: CGFloat = 15, _ fn: @escaping () -> Void) -> NSButton {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!.withSymbolConfiguration(.init(pointSize: size, weight: .semibold))!
        let b = NSButton(image: img, target: nil, action: nil)
        b.isBordered = false
        b.contentTintColor = .white
        b.toolTip = tip
        let box = chrome { _ in fn() }
        b.target = box; b.action = #selector(VEActionBox.fire(_:))
        return b
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        // Top bar
        let top = NSView(); top.translatesAutoresizingMaskIntoConstraints = false
        titleLabel = NSTextField(labelWithString: info.url.deletingPathExtension().lastPathComponent)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold); titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingMiddle
        editedLabel = NSTextField(labelWithString: "Edited")
        editedLabel.font = .systemFont(ofSize: 13); editedLabel.textColor = NSColor.white.withAlphaComponent(0.45)
        editedLabel.isHidden = !edited
        let titleStack = NSStackView(views: [titleLabel, editedLabel]); titleStack.spacing = 8
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        top.addSubview(titleStack)

        let upload = VEPillButton("")
        upload.symbol = "icloud.and.arrow.up"
        upload.toolTip = "Upload & copy link"
        upload.widthAnchor.constraint(equalToConstant: 40).isActive = true
        let ub = chrome { [weak self] _ in self?.uploadAction() }
        upload.target = ub; upload.action = #selector(VEActionBox.fire(_:))
        let exp = VEPillButton("Export")
        exp.on = true
        exp.toolTip = "Export (⌘E)"
        exp.widthAnchor.constraint(equalToConstant: 76).isActive = true
        exportButton = exp
        let eb = chrome { [weak self] s in self?.showExportMenu(from: s as? NSView) }
        exportButton.target = eb; exportButton.action = #selector(VEActionBox.fire(_:))
        let right = NSStackView(views: [upload, exportButton]); right.spacing = 8
        right.translatesAutoresizingMaskIntoConstraints = false
        top.addSubview(right)

        // Rail
        let rail = NSStackView(); rail.orientation = .vertical; rail.spacing = 12; rail.alignment = .centerX
        rail.translatesAutoresizingMaskIntoConstraints = false
        for p in Panel.allCases where p != .trim {
            let b = VERailButton(symbol: p.symbol, tip: p.title)
            let box = chrome { [weak self] _ in self?.showPanel(p) }
            b.target = box; b.action = #selector(VEActionBox.fire(_:))
            b.tag = p.rawValue
            railButtons.append(b); rail.addArrangedSubview(b)
        }
        let trimB = VERailButton(symbol: Panel.trim.symbol, tip: "Trim")
        trimB.tag = Panel.trim.rawValue
        let tbox = chrome { [weak self] _ in self?.showPanel(.trim) }
        trimB.target = tbox; trimB.action = #selector(VEActionBox.fire(_:))
        trimB.translatesAutoresizingMaskIntoConstraints = false
        railButtons.append(trimB)

        // Inspector
        inspectorScroll = NSScrollView(); inspectorScroll.translatesAutoresizingMaskIntoConstraints = false
        inspectorScroll.drawsBackground = false; inspectorScroll.hasVerticalScroller = true; inspectorScroll.autohidesScrollers = true
        inspectorDoc = VEFlippedView(frame: NSRect(x: 0, y: 0, width: 258, height: 400))
        inspectorScroll.documentView = inspectorDoc
        let sideSep = NSBox(); sideSep.boxType = .separator; sideSep.translatesAutoresizingMaskIntoConstraints = false

        // Preview + transport
        preview = VEPreviewView(frame: .zero); preview.translatesAutoresizingMaskIntoConstraints = false
        preview.playerLayer.player = player
        preview.onClick = { [weak self] p in self?.previewClicked(p) }
        timeLabel = NSTextField(labelWithString: "00:00 / 00:00")
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium); timeLabel.textColor = NSColor.white.withAlphaComponent(0.75)
        let back = iconButton("backward.end.fill", tip: "Go to start") { [weak self] in self?.seek(self?.trim.0 ?? 0) }
        playButton = iconButton("play.fill", tip: "Play/Pause (Space)", size: 18) { [weak self] in self?.togglePlay() }
        let fwd = iconButton("forward.end.fill", tip: "Go to end") { [weak self] in self?.seek(max(0, (self?.trim.1 ?? 0) - 0.05)) }
        let transport = NSStackView(views: [back, playButton, fwd]); transport.spacing = 28
        let zoomMinus = NSImageView(image: NSImage(systemSymbolName: "minus", accessibilityDescription: nil)!)
        let zoomPlus = NSImageView(image: NSImage(systemSymbolName: "plus", accessibilityDescription: nil)!)
        for v in [zoomMinus, zoomPlus] { v.contentTintColor = NSColor.white.withAlphaComponent(0.5); v.symbolConfiguration = .init(pointSize: 10, weight: .bold) }
        let tlZoom = NSSlider(value: 1, minValue: 1, maxValue: 8, target: nil, action: nil)
        tlZoom.controlSize = .small; tlZoom.widthAnchor.constraint(equalToConstant: 110).isActive = true
        tlZoom.toolTip = "Timeline zoom"
        let zb = chrome { [weak self] s in self?.timeline.scale = CGFloat((s as? NSSlider)?.doubleValue ?? 1); self?.scrollToPlayhead() }
        tlZoom.target = zb; tlZoom.action = #selector(VEActionBox.fire(_:))
        let zoomStack = NSStackView(views: [zoomMinus, tlZoom, zoomPlus]); zoomStack.spacing = 6
        for v in [timeLabel!, transport, zoomStack] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        let transportBar = NSView(); transportBar.translatesAutoresizingMaskIntoConstraints = false
        transportBar.addSubview(timeLabel); transportBar.addSubview(transport); transportBar.addSubview(zoomStack)

        // Timeline
        timeline = VETimelineView(frame: NSRect(x: 0, y: 0, width: 1000, height: VETimelineView.height))
        timeline.duration = info.duration
        timeline.thumbAspect = info.naturalSize.width / max(1, info.naturalSize.height)
        timeline.zooms = state.zooms
        let tr = trim
        timeline.trimStart = tr.0; timeline.trimEnd = tr.1
        timeline.defaultZoomLevel = state.defaultZoomLevel
        timeline.onSeek = { [weak self] t in self?.seek(t, fromTimeline: true) }
        timeline.onTrim = { [weak self] s, e, done in self?.trimChanged(s, e, done) }
        timeline.onZooms = { [weak self] z, done in self?.zoomsChanged(z, done) }
        timeline.onSelect = { [weak self] id in self?.selectZoom(id) }
        timelineScroll = NSScrollView(); timelineScroll.translatesAutoresizingMaskIntoConstraints = false
        timelineScroll.hasHorizontalScroller = true; timelineScroll.autohidesScrollers = true; timelineScroll.drawsBackground = true
        timelineScroll.backgroundColor = NSColor(white: 0.11, alpha: 1)
        timelineScroll.verticalScrollElasticity = .none
        timelineScroll.documentView = timeline
        let tlSep = NSBox(); tlSep.boxType = .separator; tlSep.translatesAutoresizingMaskIntoConstraints = false

        for v in [top, rail, trimB, inspectorScroll!, sideSep, preview!, transportBar, tlSep, timelineScroll!] as [NSView] { content.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            top.heightAnchor.constraint(equalToConstant: 52),
            titleStack.centerXAnchor.constraint(equalTo: top.centerXAnchor),
            titleStack.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            titleStack.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
            right.trailingAnchor.constraint(equalTo: top.trailingAnchor, constant: -14),
            right.centerYAnchor.constraint(equalTo: top.centerYAnchor),

            rail.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 14),
            rail.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            rail.widthAnchor.constraint(equalToConstant: 32),
            trimB.leadingAnchor.constraint(equalTo: rail.leadingAnchor),
            trimB.bottomAnchor.constraint(equalTo: tlSep.topAnchor, constant: -12),

            inspectorScroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 2),
            inspectorScroll.leadingAnchor.constraint(equalTo: rail.trailingAnchor, constant: 14),
            inspectorScroll.widthAnchor.constraint(equalToConstant: 262),
            inspectorScroll.bottomAnchor.constraint(equalTo: tlSep.topAnchor),
            sideSep.leadingAnchor.constraint(equalTo: inspectorScroll.trailingAnchor, constant: 4),
            sideSep.topAnchor.constraint(equalTo: top.bottomAnchor),
            sideSep.bottomAnchor.constraint(equalTo: tlSep.topAnchor),
            sideSep.widthAnchor.constraint(equalToConstant: 1),

            preview.topAnchor.constraint(equalTo: top.bottomAnchor),
            preview.leadingAnchor.constraint(equalTo: sideSep.trailingAnchor),
            preview.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            preview.bottomAnchor.constraint(equalTo: transportBar.topAnchor),
            transportBar.leadingAnchor.constraint(equalTo: sideSep.trailingAnchor),
            transportBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            transportBar.heightAnchor.constraint(equalToConstant: 46),
            transportBar.bottomAnchor.constraint(equalTo: tlSep.topAnchor),
            timeLabel.leadingAnchor.constraint(equalTo: transportBar.leadingAnchor, constant: 20),
            timeLabel.centerYAnchor.constraint(equalTo: transportBar.centerYAnchor),
            transport.centerXAnchor.constraint(equalTo: transportBar.centerXAnchor),
            transport.centerYAnchor.constraint(equalTo: transportBar.centerYAnchor),
            zoomStack.trailingAnchor.constraint(equalTo: transportBar.trailingAnchor, constant: -20),
            zoomStack.centerYAnchor.constraint(equalTo: transportBar.centerYAnchor),

            tlSep.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tlSep.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tlSep.bottomAnchor.constraint(equalTo: timelineScroll.topAnchor),
            tlSep.heightAnchor.constraint(equalToConstant: 1),
            timelineScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            timelineScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            timelineScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            timelineScroll.heightAnchor.constraint(equalToConstant: VETimelineView.height + 12),
        ])
        timelineScroll.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: timelineScroll, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.timeline.relayout() }
        }

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        player.isMuted = state.muted
        player.volume = Float(state.volume)
        updateTimeLabel(0)
    }

    // MARK: Panels

    func showPanel(_ p: Panel) {
        panel = p
        for b in railButtons { b.selectedState = b.tag == p.rawValue }
        rebuildInspector()
    }

    private func rebuildInspector() {
        let f = VEFormBuilder(width: 236)
        form = f
        var rows: [NSView] = []
        switch panel {
        case .cursor: rows = cursorRows(f)
        case .zoom: rows = zoomRows(f)
        case .background: rows = backgroundRows(f)
        case .audio: rows = audioRows(f)
        case .effects: rows = effectsRows(f)
        case .trim: rows = trimRows(f)
        }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 6, bottom: 20, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        inspectorDoc.subviews.forEach { $0.removeFromSuperview() }
        inspectorDoc.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: inspectorDoc.topAnchor),
            stack.leadingAnchor.constraint(equalTo: inspectorDoc.leadingAnchor),
        ])
        stack.layoutSubtreeIfNeeded()
        let h = max(stack.fittingSize.height, inspectorScroll.contentSize.height)
        inspectorDoc.frame = NSRect(x: 0, y: 0, width: 258, height: h)
    }

    private var isStudio: Bool { info.track?.cursorHidden == true }

    private func cursorRows(_ f: VEFormBuilder) -> [NSView] {
        let on = isStudio
        var r: [NSView] = [f.header("Cursor")]
        r.append(f.toggle("Show cursor", state.showCursor, enabled: on) { [weak self] v in self?.mutate { $0.showCursor = v } })
        r.append(f.gap(4))
        r.append(f.slider("Size", value: state.cursorSize, min: 0.5, max: 3, enabled: on, format: { String(format: "%.1f×", $0) }) { [weak self] v, _ in
            self?.mutate(rebuildUI: false) { $0.cursorSize = (v * 10).rounded() / 10 } })
        r.append(f.gap(4))
        r.append(f.header("Style"))
        var styles: [VESwatch] = []
        for s in [VECursorStyle.classic, .outlined, .dot] {
            let sw = VESwatch(size: 48)
            let (img, _) = VECursorArt.sprite(s)
            sw.image_ = VEEditorController.paddedIcon(img)
            sw.on = state.cursorStyle == s
            sw.isEnabled = on
            f.swatchAction(sw) { [weak self] in
                for (i, x) in styles.enumerated() { x.on = i == s.rawValue }
                self?.mutate(rebuildUI: false) { $0.cursorStyle = s }
            }
            styles.append(sw)
        }
        r.append(f.row(styles + [f.spacer()]))
        r.append(f.gap(4))
        r.append(f.header("Motion"))
        r.append(f.pills(["Natural", "Smooth"], selected: state.smoothCursor ? 1 : 0, enabled: on) { [weak self] i in
            self?.mutate(rebuildUI: false) { $0.smoothCursor = i == 1 } })
        r.append(f.gap(4))
        r.append(f.header("Clicks"))
        r.append(f.check("Press effect", state.pressEffect, enabled: on) { [weak self] v in self?.mutate(rebuildUI: false) { $0.pressEffect = v } })
        r.append(f.check("Ripple animation", state.rippleAnimation, enabled: on) { [weak self] v in self?.mutate(rebuildUI: false) { $0.rippleAnimation = v } })
        if !on {
            r.append(f.gap(6))
            r.append(f.note(info.track == nil
                ? "This recording has no cursor data. Record in Studio Mode to restyle, resize and smooth the cursor."
                : "The cursor is part of this recording. Record in Studio Mode to restyle, resize and smooth it. Zooms can still follow it."))
        }
        return r
    }

    private func zoomRows(_ f: VEFormBuilder) -> [NSView] {
        var r: [NSView] = []
        if let id = selectedZoom, let z = state.zooms.first(where: { $0.id == id }) {
            r.append(f.slider("Zoom level", value: z.level * 100, min: 100, max: 300, format: { "\(Int($0.rounded()))%" }) { [weak self] v, _ in
                self?.mutate(rebuildUI: false) { st in
                    if let i = st.zooms.firstIndex(where: { $0.id == id }) { st.zooms[i].level = (v / 5).rounded() * 5 / 100; st.defaultZoomLevel = st.zooms[i].level }
                }
                self?.syncTimelineZooms()
            })
            r.append(f.button("Apply Zoom Level to All") { [weak self] in
                self?.mutate { st in let lvl = st.zooms.first(where: { $0.id == id })?.level ?? 1.5; for i in st.zooms.indices { st.zooms[i].level = lvl } }
                self?.syncTimelineZooms()
            })
            r.append(f.gap(6))
            r.append(f.header("Zoom mode"))
            r.append(f.pills(["Follow Cursor", "Manual"], selected: z.mode == .follow ? 0 : 1) { [weak self] i in
                self?.mutate { st in if let k = st.zooms.firstIndex(where: { $0.id == id }) { st.zooms[k].mode = i == 0 ? .follow : .manual } }
                self?.syncTimelineZooms()
            })
            if z.mode == .manual {
                r.append(f.note("Click on the preview to choose where this zoom focuses."))
            } else if info.track == nil {
                r.append(f.note("No cursor data was recorded, so this zoom stays centered. Switch to Manual to pick a focus point."))
            }
            r.append(f.gap(6))
            r.append(f.header("Animation"))
            r.append(f.slider("Ease in / out", value: state.zoomAnimation, min: 0.15, max: 1.5, format: { String(format: "%.2fs", $0) }) { [weak self] v, _ in
                self?.mutate(rebuildUI: false) { $0.zoomAnimation = v } })
            r.append(f.gap(6))
            r.append(f.button("Delete Zoom  ⌫") { [weak self] in self?.deleteSelectedZoom() })
        } else {
            r.append(f.header("Zoom"))
            r.append(f.note("Click or drag in the zoom track under the preview to add a zoom. Select a zoom to change its level and focus."))
            r.append(f.gap(4))
            r.append(f.button("Add Zoom at Playhead") { [weak self] in self?.addZoomAtPlayhead() })
            let clicks = info.track?.events.contains { $0.kind == .down } ?? false
            r.append(f.button("Add Zooms from Clicks", enabled: clicks) { [weak self] in self?.addAutoZooms() })
            if !clicks { r.append(f.note("Smart zooms need click data from a Lenscap recording.")) }
            r.append(f.gap(6))
            r.append(f.slider("Default zoom level", value: state.defaultZoomLevel * 100, min: 100, max: 300, format: { "\(Int($0.rounded()))%" }) { [weak self] v, _ in
                self?.mutate(rebuildUI: false, rebuildPreview: false) { $0.defaultZoomLevel = (v / 5).rounded() * 5 / 100 }
                self?.timeline.defaultZoomLevel = self?.state.defaultZoomLevel ?? 1.5
            })
            r.append(f.header("Animation"))
            r.append(f.slider("Ease in / out", value: state.zoomAnimation, min: 0.15, max: 1.5, format: { String(format: "%.2fs", $0) }) { [weak self] v, _ in
                self?.mutate(rebuildUI: false) { $0.zoomAnimation = v } })
            if !state.zooms.isEmpty {
                r.append(f.gap(6))
                r.append(f.button("Remove All Zooms") { [weak self] in self?.timeline.zooms = []; self?.zoomsChanged([], true) })
            }
        }
        return r
    }

    private func backgroundRows(_ f: VEFormBuilder) -> [NSView] {
        var r: [NSView] = [f.header("Background")]
        let none = VEPillButton("None")
        none.on = state.bgKind == .none
        let nb = f.target { [weak self] _ in self?.mutate { $0.bgKind = .none } }
        none.target = nb; none.action = #selector(VEActionBox.fire(_:))
        none.widthAnchor.constraint(equalToConstant: 236).isActive = true
        r.append(none)
        r.append(f.gap(4))
        let more = NSButton(title: "", target: nil, action: nil)
        more.isBordered = false
        more.attributedTitle = NSAttributedString(string: showMoreGradients ? "Show less ⌃" : "Show more ⌄",
                                                  attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.55)])
        let mb = f.target { [weak self] _ in self?.showMoreGradients.toggle(); self?.rebuildInspector() }
        more.target = mb; more.action = #selector(VEActionBox.fire(_:))
        r.append(f.header("Gradients", trailing: more))
        let count = showMoreGradients ? VEGradient.all.count : 10
        var grads: [NSView] = []
        for i in 0..<count {
            let sw = VESwatch(size: 46)
            if let img = VEGradient.all[i].image(size: CGSize(width: 92, height: 92)) { sw.image_ = NSImage(cgImage: img, size: NSSize(width: 46, height: 46)) }
            sw.on = state.bgKind == .gradient && state.bgGradient == i
            f.swatchAction(sw) { [weak self] in self?.mutate { $0.bgKind = .gradient; $0.bgGradient = i } }
            grads.append(sw)
        }
        r.append(f.grid(grads, columns: 5, spacing: 1))
        r.append(f.gap(4))
        r.append(f.header("Wallpapers"))
        var walls: [NSView] = []
        for i in 0..<min(4, Wallpapers.builtinCount) {
            let sw = VESwatch(size: 46)
            if let img = Wallpapers.builtin(i, size: CGSize(width: 92, height: 92)) { sw.image_ = NSImage(cgImage: img, size: NSSize(width: 46, height: 46)) }
            sw.on = state.bgKind == .wallpaper && state.bgWallpaper == i
            f.swatchAction(sw) { [weak self] in self?.mutate { $0.bgKind = .wallpaper; $0.bgWallpaper = i } }
            walls.append(sw)
        }
        if !state.bgImagePath.isEmpty, let img = NSImage(contentsOfFile: state.bgImagePath) {
            let sw = VESwatch(size: 46); sw.image_ = img
            sw.on = state.bgKind == .image
            f.swatchAction(sw) { [weak self] in self?.mutate { $0.bgKind = .image } }
            walls.append(sw)
        }
        let plus = VESwatch(size: 46); plus.dashedPlus = true; plus.symbol = "plus"; plus.toolTip = "Choose an image…"
        f.swatchAction(plus) { [weak self] in self?.chooseBackgroundImage() }
        walls.append(plus)
        r.append(f.grid(walls, columns: 5, spacing: 1))
        r.append(f.gap(4))
        r.append(f.header("Plain color"))
        var colors: [NSView] = []
        for hex in VEPalette.plain {
            let sw = VESwatch(size: 26); sw.circle = true; sw.fill = NSColor(hex: hex)
            sw.on = state.bgKind == .color && state.bgColor.uppercased() == hex
            f.swatchAction(sw) { [weak self] in self?.mutate { $0.bgKind = .color; $0.bgColor = hex } }
            colors.append(sw)
        }
        r.append(f.grid(colors, columns: 9, spacing: 0))
        r.append(f.gap(4))
        r.append(f.header("Aspect ratio"))
        let pop = NSPopUpButton(frame: .zero, pullsDown: false)
        for a in VEAspect.allCases { pop.addItem(withTitle: a.title) }
        pop.selectItem(at: VEAspect.allCases.firstIndex(of: state.aspect) ?? 0)
        pop.widthAnchor.constraint(equalToConstant: 236).isActive = true
        let pb = f.target { [weak self] s in
            guard let i = (s as? NSPopUpButton)?.indexOfSelectedItem else { return }
            self?.mutate { $0.aspect = VEAspect.allCases[i] }
        }
        pop.target = pb; pop.action = #selector(VEActionBox.fire(_:))
        r.append(pop)
        r.append(f.gap(2))
        let hasBG = state.hasBackground
        r.append(f.slider("Padding", value: state.padding * 100, min: 0, max: 25, enabled: hasBG, format: { "\(Int($0.rounded()))%" }) { [weak self] v, _ in
            self?.mutate(rebuildUI: false) { $0.padding = v / 100 } })
        r.append(f.slider("Corner radius", value: state.cornerRadius * 1000, min: 0, max: 80, enabled: hasBG, format: { "\(Int($0.rounded()))" }) { [weak self] v, _ in
            self?.mutate(rebuildUI: false) { $0.cornerRadius = v / 1000 } })
        r.append(f.slider("Shadow", value: state.shadow * 100, min: 0, max: 100, enabled: hasBG, format: { "\(Int($0.rounded()))%" }) { [weak self] v, _ in
            self?.mutate(rebuildUI: false) { $0.shadow = v / 100 } })
        return r
    }

    private func audioRows(_ f: VEFormBuilder) -> [NSView] {
        var r: [NSView] = [f.header("Audio")]
        r.append(f.toggle("Mute audio", state.muted, enabled: info.hasAudio) { [weak self] v in
            self?.mutate(rebuildPreview: false) { $0.muted = v }; self?.player.isMuted = v })
        r.append(f.slider("Volume", value: state.volume * 100, min: 0, max: 200, enabled: info.hasAudio && !state.muted, format: { "\(Int($0.rounded()))%" }) { [weak self] v, _ in
            self?.mutate(rebuildUI: false, rebuildPreview: false) { $0.volume = v / 100 }; self?.player.volume = Float(min(1, v / 100)) })
        if !info.hasAudio { r.append(f.note("This recording has no audio track.")) }
        return r
    }

    private func effectsRows(_ f: VEFormBuilder) -> [NSView] {
        var r: [NSView] = [f.header("Motion Blur")]
        r.append(f.toggle("Motion blur", state.motionBlur) { [weak self] v in self?.mutate { $0.motionBlur = v } })
        r.append(f.slider("Intensity", value: state.motionBlurIntensity * 100, min: 5, max: 100, enabled: state.motionBlur, format: { "\(Int($0.rounded()))%" }) { [weak self] v, _ in
            self?.mutate(rebuildUI: false) { $0.motionBlurIntensity = v / 100 } })
        r.append(f.note("Adds natural blur while the view zooms or pans, for smoother, more cinematic movement."))
        return r
    }

    private func trimRows(_ f: VEFormBuilder) -> [NSView] {
        let (s, e) = trim
        var r: [NSView] = [f.header("Trim")]
        for (k, v) in [("Start", s), ("End", e), ("Duration", e - s)] {
            let l = NSTextField(labelWithString: k); l.textColor = NSColor.white.withAlphaComponent(0.6); l.font = .systemFont(ofSize: 12)
            let val = NSTextField(labelWithString: VEEditorController.clock(v, precise: true))
            val.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold); val.textColor = .white
            r.append(f.row([l, f.spacer(), val]))
        }
        r.append(f.gap(4))
        r.append(f.button("Set Start to Playhead") { [weak self] in
            guard let self else { return }; self.trimChanged(min(self.player.currentTime().seconds, e - 0.2), e, true) })
        r.append(f.button("Set End to Playhead") { [weak self] in
            guard let self else { return }; self.trimChanged(s, max(self.player.currentTime().seconds, s + 0.2), true) })
        r.append(f.button("Reset Trim") { [weak self] in guard let self else { return }; self.trimChanged(0, self.info.duration, true) })
        r.append(f.note("Drag the yellow handles at both ends of the filmstrip to trim."))
        return r
    }

    static func paddedIcon(_ cg: CGImage) -> NSImage {
        let s = NSSize(width: 48, height: 48)
        return NSImage(size: s, flipped: false) { r in
            NSColor.white.withAlphaComponent(0.08).setFill(); r.fill()
            let h: CGFloat = 34, w = h * CGFloat(cg.width) / CGFloat(cg.height)
            NSImage(cgImage: cg, size: .zero).draw(in: NSRect(x: (r.width - w) / 2 + 2, y: (r.height - h) / 2, width: w, height: h))
            return true
        }
    }

    // MARK: State changes

    var trim: (Double, Double) { state.trimRange(duration: info.duration) }

    /// Apply an edit-state change from outside (harnesses / scripting).
    func apply(_ fn: (inout VEEditState) -> Void) {
        mutate(fn)
        syncTimelineZooms()
        let (s, e) = trim
        timeline.trimStart = s; timeline.trimEnd = e
    }

    private func syncTimelineZooms() { timeline.zooms = state.zooms; timeline.selectedZoom = selectedZoom }

    private func mutate(rebuildUI: Bool = true, rebuildPreview: Bool = true, _ fn: (inout VEEditState) -> Void) {
        var s = state
        fn(&s)
        guard s != state else { return }
        state = s
        markEdited()
        if rebuildPreview { self.rebuildPreview() }
        if rebuildUI { rebuildInspector() }
    }

    private func markEdited() {
        edited = true
        editedLabel.isHidden = false
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if let self { self.state.save(for: self.url) } } }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    private func trimChanged(_ s: Double, _ e: Double, _ done: Bool) {
        state.trimStart = s; state.trimEnd = e
        timeline.trimStart = s; timeline.trimEnd = e
        if done { markEdited(); if panel == .trim { rebuildInspector() } }
    }

    private func zoomsChanged(_ z: [VEZoom], _ done: Bool) {
        state.zooms = z
        if let id = selectedZoom, !z.contains(where: { $0.id == id }) { selectedZoom = nil; timeline.selectedZoom = nil }
        rebuildPreview()
        if done { markEdited(); if panel == .zoom { rebuildInspector() } }
    }

    func selectZoom(_ id: UUID?) {
        selectedZoom = id
        timeline.selectedZoom = id
        if id != nil, panel != .zoom { showPanel(.zoom) } else if panel == .zoom { rebuildInspector() }
        if let id, let z = state.zooms.first(where: { $0.id == id }), !(z.start...z.end).contains(player.currentTime().seconds) {
            seek(min(z.end, z.start + min(z.duration / 2, state.zoomAnimation + 0.1)))
        }
    }

    private func deleteSelectedZoom() {
        guard let id = selectedZoom else { return }
        let z = state.zooms.filter { $0.id != id }
        selectedZoom = nil; timeline.selectedZoom = nil; timeline.zooms = z
        zoomsChanged(z, true)
    }

    private func addZoomAtPlayhead() {
        let t = player.currentTime().seconds
        var z = VEZoom(start: max(0, t - 0.2), end: min(info.duration, t + 2), level: state.defaultZoomLevel)
        if state.zooms.contains(where: { $0.start < z.end && $0.end > z.start }) { HUD.show("A zoom already covers this time", symbol: "plus.magnifyingglass"); return }
        if info.track == nil { z.mode = .manual }
        let all = (state.zooms + [z]).sorted { $0.start < $1.start }
        timeline.zooms = all
        zoomsChanged(all, true)
        selectZoom(z.id)
    }

    private func addAutoZooms() {
        guard let track = info.track else { return }
        let all = VEZoomMath.autoZooms(track: track, duration: info.duration, level: state.defaultZoomLevel, existing: state.zooms)
        let added = all.count - state.zooms.count
        timeline.zooms = all
        zoomsChanged(all, true)
        HUD.show(added > 0 ? "Added \(added) zoom\(added == 1 ? "" : "s") from clicks" : "No new click clusters found", symbol: "plus.magnifyingglass")
    }

    private func previewClicked(_ p: CGPoint) {
        guard let r = renderer else { return }
        guard panel == .zoom, let id = selectedZoom, let z = state.zooms.first(where: { $0.id == id }), z.mode == .manual else { return }
        let n = r.normalizedSource(fromOutput: CGPoint(x: p.x * r.output.width, y: p.y * r.output.height))
        mutate(rebuildUI: false) { st in if let i = st.zooms.firstIndex(where: { $0.id == id }) { st.zooms[i].focusX = n.x; st.zooms[i].focusY = n.y } }
        if !(z.start...z.end).contains(player.currentTime().seconds) { seek(z.start + z.duration / 2) }
    }

    private func chooseBackgroundImage() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        guard let w = window else { return }
        p.beginSheetModal(for: w) { [weak self] resp in
            MainActor.assumeIsolated {
                guard resp == .OK, let u = p.url else { return }
                self?.mutate { $0.bgKind = .image; $0.bgImagePath = u.path }
            }
        }
    }

    // MARK: Preview

    private func backgroundImage(size: CGSize) -> CGImage? {
        switch state.bgKind {
        case .wallpaper: return Wallpapers.builtin(state.bgWallpaper, size: size)
        case .image: return NSImage(contentsOfFile: state.bgImagePath).flatMap { $0.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        default: return nil
        }
    }

    private func rebuildPreview(immediate: Bool = false) {
        rebuildWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.doRebuildPreview() } }
        rebuildWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (immediate ? 0 : 0.04), execute: w)
    }

    private func doRebuildPreview() {
        buildGeneration += 1
        let gen = buildGeneration
        let size = VEGeometry.scaled(VEGeometry.canvasSize(source: info.naturalSize, aspect: state.aspect), resolution: .original, maxLong: 1600)
        let bg = backgroundImage(size: size)
        let st = state
        let info = self.info
        Task { [weak self] in
            guard let built = try? await VEPipeline.build(info: info, state: st, output: size, trimmed: false, backgroundImage: bg),
                  let self, gen == self.buildGeneration else { return }
            self.renderer = built.renderer
            if let item = self.item {
                item.videoComposition = built.videoComposition
                if self.player.rate == 0 {
                    await self.player.seek(to: self.player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
                }
            } else {
                let it = AVPlayerItem(asset: built.asset)
                it.videoComposition = built.videoComposition
                self.item = it
                self.player.replaceCurrentItem(with: it)
                await self.player.seek(to: CMTime(seconds: self.trim.0, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }

    private func loadThumbnails() {
        let asset = info.asset
        let dur = info.duration
        let n = max(8, min(60, Int(dur * 2)))
        Task { [weak self] in
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 240, height: 140)
            gen.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
            let times = (0..<n).map { CMTime(seconds: dur * (Double($0) + 0.5) / Double(n), preferredTimescale: 600) }
            var out: [(Double, CGImage)] = []
            for await r in gen.images(for: times) {
                if let img = try? r.image { out.append((r.requestedTime.seconds, img)) }
            }
            self?.timeline.thumbs = out
        }
    }

    // MARK: Transport

    private func tick(_ t: Double) {
        guard t.isFinite else { return }
        let e = trim.1
        if player.rate != 0, t >= e - 0.01 {
            player.pause()
            player.seek(to: CMTime(seconds: e, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            updatePlayIcon()
        }
        timeline.playhead = min(t, info.duration)
        updateTimeLabel(t)
        if player.rate != 0 { scrollToPlayhead() }
    }

    private func updateTimeLabel(_ t: Double) {
        timeLabel.stringValue = "\(VEEditorController.clock(max(0, t)))  /  \(VEEditorController.clock(info.duration))"
    }

    static func clock(_ t: Double, precise: Bool = false) -> String {
        precise ? String(format: "%02d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
                : String(format: "%02d:%02d", Int(t) / 60, Int(t) % 60)
    }

    private func scrollToPlayhead() {
        let x = timeline.x(timeline.playhead)
        let vis = timelineScroll.contentView.bounds
        if x < vis.minX + 20 || x > vis.maxX - 20 { timeline.scroll(NSPoint(x: max(0, x - vis.width / 3), y: 0)) }
    }

    func seek(_ t: Double, fromTimeline: Bool = false) {
        let c = min(max(0, t), info.duration)
        player.seek(to: CMTime(seconds: c, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if !fromTimeline { timeline.playhead = c }
        updateTimeLabel(c)
    }

    func togglePlay() {
        if player.rate != 0 { player.pause() } else {
            let (s, e) = trim
            let t = player.currentTime().seconds
            if t < s || t >= e - 0.05 { seek(s) }
            player.play()
        }
        updatePlayIcon()
    }

    private func updatePlayIcon() {
        playButton.image = NSImage(systemSymbolName: player.rate != 0 ? "pause.fill" : "play.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .semibold))
    }

    func handleKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        switch Int(e.keyCode) {
        case 49 where mods.isEmpty: togglePlay(); return true
        case 51, 117:
            if mods.isEmpty, selectedZoom != nil { deleteSelectedZoom(); return true }
        case 123 where mods.isEmpty:
            seek(player.currentTime().seconds - (e.modifierFlags.contains(.shift) ? 1 : 1 / info.fps)); return true
        case 124 where mods.isEmpty:
            seek(player.currentTime().seconds + (e.modifierFlags.contains(.shift) ? 1 : 1 / info.fps)); return true
        case 53:
            if selectedZoom != nil { selectZoom(nil); return true }
        default: break
        }
        if mods == .command, e.charactersIgnoringModifiers == "e" { exportVideo(gif: false); return true }
        return false
    }

    // MARK: Export

    private func showExportMenu(from view: NSView?) {
        menuBoxes.removeAll()
        let m = NSMenu()
        func item(_ title: String, _ symbol: String?, _ fn: @escaping () -> Void) -> NSMenuItem {
            let box = VEActionBox { _ in fn() }
            menuBoxes.append(box)
            let i = NSMenuItem(title: title, action: #selector(VEActionBox.fire(_:)), keyEquivalent: "")
            i.target = box
            if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            return i
        }
        m.addItem(item("Export MP4", "film") { [weak self] in self?.exportVideo(gif: false) })
        m.addItem(item("Export GIF", "photo.on.rectangle.angled") { [weak self] in self?.exportVideo(gif: true) })
        m.addItem(.separator())
        m.addItem(item("Save As…", "square.and.arrow.down") { [weak self] in self?.saveAs() })
        m.addItem(item("Copy Video", "doc.on.doc") { [weak self] in self?.copyVideo() })
        m.addItem(item("Upload & Copy Link", "icloud.and.arrow.up") { [weak self] in self?.uploadAction() })
        m.addItem(.separator())
        let resItem = NSMenuItem(title: "Resolution", action: nil, keyEquivalent: "")
        resItem.image = NSImage(systemSymbolName: "rectangle.arrowtriangle.2.outward", accessibilityDescription: nil)
        let res = NSMenu()
        let size = VEGeometry.canvasSize(source: info.naturalSize, aspect: state.aspect)
        for r in VEResolution.allCases {
            let s = VEGeometry.scaled(size, resolution: r)
            let i = item("\(r.title)  (\(Int(s.width))×\(Int(s.height)))", nil) { [weak self] in
                self?.mutate(rebuildUI: false, rebuildPreview: false) { $0.resolution = r } }
            i.state = state.resolution == r ? .on : .off
            res.addItem(i)
        }
        resItem.submenu = res
        m.addItem(resItem)
        let fmtItem = NSMenuItem(title: "Format", action: nil, keyEquivalent: "")
        fmtItem.image = NSImage(systemSymbolName: "aspectratio", accessibilityDescription: nil)
        let fmt = NSMenu()
        for a in VEAspect.allCases {
            let i = item(a.title, nil) { [weak self] in self?.mutate { $0.aspect = a } }
            i.state = state.aspect == a ? .on : .off
            fmt.addItem(i)
        }
        fmtItem.submenu = fmt
        m.addItem(fmtItem)
        let v = view ?? exportButton!
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: v.bounds.height + 4), in: v)
    }

    private func showProgress(_ text: String) {
        guard let content = window?.contentView else { return }
        let bg = Theme.hudBackground(frame: NSRect(x: 0, y: 0, width: 220, height: 96))
        let spin = NSProgressIndicator(); spin.style = .spinning; spin.controlSize = .regular; spin.startAnimation(nil)
        let l = NSTextField(labelWithString: text); l.textColor = .white; l.font = .systemFont(ofSize: 13, weight: .semibold)
        let s = NSStackView(views: [spin, l]); s.orientation = .vertical; s.spacing = 10
        s.frame = bg.bounds.insetBy(dx: 10, dy: 14)
        bg.addSubview(s)
        bg.frame.origin = NSPoint(x: content.bounds.midX - 110, y: content.bounds.midY - 48)
        bg.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        content.addSubview(bg)
        progressOverlay = bg
        exportButton.isEnabled = false
    }

    private func hideProgress() {
        progressOverlay?.removeFromSuperview(); progressOverlay = nil
        exportButton.isEnabled = true
        exporting = false
    }

    /// Render to a temporary file (mp4 or gif).
    func renderTemp(gif: Bool) async throws -> URL {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("LenscapVE-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let base = info.url.deletingPathExtension().lastPathComponent
        let mp4 = tmp.appendingPathComponent(base + (gif ? "-src" : "") + ".mp4")
        let st = state
        let size = VEPipeline.exportSize(info: info, state: st)
        let bg = backgroundImage(size: size)
        try await VEPipeline.exportMP4(info: info, state: st, backgroundImage: bg, to: mp4)
        guard gif else { return mp4 }
        let out = tmp.appendingPathComponent(base + ".gif")
        try await RecGIF.make(from: mp4, range: nil, fps: max(5, Prefs.int(PrefKey.gifFPS)),
                              maxWidth: max(160, Prefs.int(PrefKey.gifMaxWidth)), to: out)
        try? FileManager.default.removeItem(at: mp4)
        return out
    }

    private func run(_ label: String, gif: Bool, then: @escaping (URL) -> Void) {
        guard !exporting else { return }
        exporting = true
        player.pause(); updatePlayIcon()
        state.save(for: url)
        showProgress(label)
        Task { [weak self] in
            guard let self else { return }
            do {
                let u = try await self.renderTemp(gif: gif)
                self.hideProgress()
                then(u)
            } catch {
                self.hideProgress()
                HUD.show("Export failed: \(error.localizedDescription)", symbol: "exclamationmark.triangle", duration: 3)
            }
        }
    }

    func exportVideo(gif: Bool) {
        run(gif ? "Exporting GIF…" : "Exporting video…", gif: gif) { tmp in
            let kind: CaptureKind = gif ? .gif : .video
            let dest = Output.newURL(kind: kind, ext: gif ? "gif" : "mp4", inUserFolder: true)
            do { try FileManager.default.moveItem(at: tmp, to: dest) } catch {
                HUD.show("Couldn't save export", symbol: "exclamationmark.triangle"); return
            }
            let item = CapturedItem(url: dest, kind: kind, savedToUserFolder: true)
            Hub.addHistory(item)
            Hub.showQuickAccess(item)
            HUD.show(gif ? "GIF exported" : "Video exported", symbol: "checkmark.circle")
        }
    }

    private func saveAs() {
        run("Exporting video…", gif: false) { [weak self] tmp in
            guard let self, let w = self.window else { return }
            let p = NSSavePanel()
            p.allowedContentTypes = [.mpeg4Movie]
            p.nameFieldStringValue = self.info.url.deletingPathExtension().lastPathComponent + " edited.mp4"
            p.directoryURL = Prefs.saveDirectory
            p.beginSheetModal(for: w) { resp in
                guard resp == .OK, let dest = p.url else { return }
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.moveItem(at: tmp, to: dest)
            }
        }
    }

    private func copyVideo() {
        run("Preparing video…", gif: false) { tmp in
            let dest = Output.newURL(kind: .video, ext: "mp4", inUserFolder: false)
            try? FileManager.default.moveItem(at: tmp, to: dest)
            Output.copyFile(dest)
            HUD.show("Video copied", symbol: "doc.on.clipboard")
        }
    }

    private func uploadAction() {
        guard Hub.uploadConfigured() else { Hub.upload(info.url, nil); return }
        run("Preparing upload…", gif: false) { tmp in
            let dest = Output.newURL(kind: .video, ext: "mp4", inUserFolder: false)
            try? FileManager.default.moveItem(at: tmp, to: dest)
            Hub.upload(dest, nil)
        }
    }

    // MARK: Window

    func windowWillClose(_ notification: Notification) {
        player.pause()
        if let o = timeObserver { player.removeTimeObserver(o); timeObserver = nil }
        saveWork?.cancel()
        if edited { state.save(for: url) }
        player.replaceCurrentItem(with: nil)
        VideoEditor.closed(self)
    }

    func windowDidResize(_ notification: Notification) {
        timeline.relayout()
        rebuildInspector()
    }
}
