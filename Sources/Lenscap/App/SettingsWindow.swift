import AppKit
import SwiftUI

// MARK: - Window

@MainActor
enum SettingsWindow {
    private static var window: NSWindow?
    static let nav = SettingsNav()

    static func show() { show(pane: nil) }

    static func show(pane: String?) {
        if let pane, let p = SettingsPane(rawValue: pane) { nav.pane = p }
        if window == nil {
            let host = NSHostingController(rootView: SettingsRoot(nav: nav))
            host.sizingOptions = []
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 580),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.contentViewController = host
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "Lenscap Settings"
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 720, height: 460)
            w.setContentSize(NSSize(width: 780, height: 580))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Used by the render harness.
    static var currentWindow: NSWindow? { window }
}

final class SettingsNav: ObservableObject {
    @Published var pane: SettingsPane = .general
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, shortcuts, quickAccess, wallpaper, screenshots, recording, annotate, uploads, advanced, about
    var id: String { rawValue }
    static var sidebarItems: [SettingsPane] { allCases.filter { $0 != .about } }

    var title: String {
        switch self {
        case .general: return "General"
        case .shortcuts: return "Shortcuts"
        case .quickAccess: return "Quick Access"
        case .wallpaper: return "Wallpaper"
        case .screenshots: return "Screenshots"
        case .recording: return "Screen Recording"
        case .annotate: return "Annotate"
        case .uploads: return "Uploads"
        case .advanced: return "Advanced"
        case .about: return "About"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .shortcuts: return "command"
        case .quickAccess: return "rectangle.stack.fill"
        case .wallpaper: return "photo.fill"
        case .screenshots: return "camera.fill"
        case .recording: return "video.fill"
        case .annotate: return "pencil.tip"
        case .uploads: return "icloud.fill"
        case .advanced: return "wrench.and.screwdriver.fill"
        case .about: return "info"
        }
    }
    var tint: Color {
        switch self {
        case .general, .shortcuts: return Color(white: 0.52)
        case .quickAccess: return Color(red: 0.16, green: 0.68, blue: 0.38)
        case .wallpaper: return Color(red: 0.18, green: 0.70, blue: 0.78)
        case .screenshots: return Color(red: 0.13, green: 0.50, blue: 0.96)
        case .recording: return Color(red: 0.92, green: 0.23, blue: 0.27)
        case .annotate: return Color(red: 0.97, green: 0.55, blue: 0.16)
        case .uploads: return Color(red: 0.20, green: 0.60, blue: 0.98)
        case .advanced: return Color(red: 0.55, green: 0.33, blue: 0.90)
        case .about: return Color(white: 0.45)
        }
    }
}

// MARK: - Root layout

struct SettingsRoot: View {
    @ObservedObject var nav: SettingsNav

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(nav: nav)
                .frame(width: 214)
            Divider().opacity(0.6)
            ZStack(alignment: .topLeading) {
                Color(nsColor: .windowBackgroundColor)
                paneView
                    .id(nav.pane)
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 720, minHeight: 460)
    }

    @ViewBuilder private var paneView: some View {
        switch nav.pane {
        case .general: GeneralPane()
        case .shortcuts: ShortcutsPane()
        case .quickAccess: QuickAccessPane()
        case .wallpaper: WallpaperPane()
        case .screenshots: ScreenshotsPane()
        case .recording: RecordingPane()
        case .annotate: AnnotatePane()
        case .uploads: UploadsPane()
        case .advanced: AdvancedPane()
        case .about: AboutPane()
        }
    }
}

struct SettingsSidebar: View {
    @ObservedObject var nav: SettingsNav

    var body: some View {
        ZStack {
            SVisualEffect(material: .sidebar)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                        .resizable().frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Lenscap").font(.system(size: 13, weight: .semibold))
                        Text("Version \(SettingsInfo.version)").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 50)
                .padding(.bottom, 14)
                ForEach(SettingsPane.sidebarItems) { p in
                    SidebarItem(pane: p, selected: nav.pane == p) { nav.pane = p }
                }
                Spacer(minLength: 8)
                SidebarItem(pane: .about, selected: nav.pane == .about) { nav.pane = .about }
                    .padding(.bottom, 12)
            }
            .padding(.horizontal, 10)
        }
    }
}

struct SidebarItem: View {
    let pane: SettingsPane
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                SIconTile(symbol: pane.symbol, tint: pane.tint, size: 22)
                Text(pane.title).font(.system(size: 13))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(selected ? 0.10 : (hover ? 0.05 : 0)))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct SIconTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 22
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(LinearGradient(colors: [tint.opacity(0.82), tint], startPoint: .top, endPoint: .bottom))
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            )
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
    }
}

struct SVisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

enum SettingsInfo {
    static var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return v
    }
}

// MARK: - Building blocks (pane, section, card, rows)

/// Scrollable pane with a title aligned with the traffic-light row.
struct SPane<Content: View, Accessory: View>: View {
    let title: String
    let content: Content
    let accessory: Accessory

    init(_ title: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.system(size: 15, weight: .semibold))
                Spacer()
                accessory
            }
            .padding(.horizontal, 24)
            .frame(height: 52)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) { content }
                    .padding(.horizontal, 24)
                    .padding(.top, 6)
                    .padding(.bottom, 26)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

extension SPane where Accessory == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(title, accessory: { EmptyView() }, content: content)
    }
}

/// Section header + optional description + card.
struct SSection<Content: View>: View {
    let title: String?
    let description: String?
    let icon: String?
    let content: Content

    init(_ title: String?, description: String? = nil, icon: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.description = description
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if let icon { Image(systemName: icon).font(.system(size: 12, weight: .semibold)) }
                        Text(title).font(.system(size: 13, weight: .semibold))
                    }
                    if let description {
                        Text(description).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 2)
            }
            SCard { content }
        }
    }
}

/// Rounded gray card; separate rows with `SDivider`.
struct SCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            )
    }
}

struct SDivider: View {
    var body: some View { Divider().padding(.horizontal, 12).opacity(0.7) }
}

/// One row: label (+ gray description) on the left, control on the right.
struct SRow<Control: View>: View {
    let title: String
    let description: String?
    let disabled: Bool
    let control: Control

    init(_ title: String, description: String? = nil, disabled: Bool = false, @ViewBuilder control: () -> Control) {
        self.title = title
        self.description = description
        self.disabled = disabled
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                if let description {
                    Text(description).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .opacity(disabled ? 0.45 : 1)
            Spacer(minLength: 8)
            control.disabled(disabled)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, description == nil ? 7 : 9)
        .frame(minHeight: 40)
    }
}

/// Free-form content inside a card with standard padding.
struct SBlock<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        content.padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Pref-bound controls

struct SToggle: View {
    @AppStorage private var value: Bool
    let onChange: ((Bool) -> Void)?
    init(_ key: String, onChange: ((Bool) -> Void)? = nil) {
        _value = AppStorage(wrappedValue: false, key)
        self.onChange = onChange
    }
    var body: some View {
        Toggle("", isOn: $value)
            .toggleStyle(.switch).controlSize(.small).labelsHidden()
            .onChange(of: value) { _, v in onChange?(v) }
    }
}

struct SToggleRow: View {
    let title: String
    var description: String? = nil
    let key: String
    var disabled = false
    var onChange: ((Bool) -> Void)? = nil
    var body: some View {
        SRow(title, description: description, disabled: disabled) { SToggle(key, onChange: onChange) }
    }
}

struct SStringPicker: View {
    @AppStorage private var value: String
    let options: [(String, String)]
    let onChange: ((String) -> Void)?
    init(_ key: String, _ options: [(String, String)], onChange: ((String) -> Void)? = nil) {
        _value = AppStorage(wrappedValue: options.first?.0 ?? "", key)
        self.options = options
        self.onChange = onChange
    }
    var body: some View {
        Picker("", selection: $value) {
            ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        }
        .labelsHidden().pickerStyle(.menu).fixedSize()
        .onChange(of: value) { _, v in onChange?(v) }
    }
}

struct SIntPicker: View {
    @AppStorage private var value: Int
    let options: [(Int, String)]
    init(_ key: String, _ options: [(Int, String)]) {
        _value = AppStorage(wrappedValue: options.first?.0 ?? 0, key)
        self.options = options
    }
    var body: some View {
        Picker("", selection: $value) {
            ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        }
        .labelsHidden().pickerStyle(.menu).fixedSize()
    }
}

struct SDoublePicker: View {
    @AppStorage private var value: Double
    let options: [(Double, String)]
    init(_ key: String, _ options: [(Double, String)]) {
        _value = AppStorage(wrappedValue: options.first?.0 ?? 0, key)
        self.options = options
    }
    var body: some View {
        Picker("", selection: $value) {
            ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        }
        .labelsHidden().pickerStyle(.menu).fixedSize()
    }
}

struct SBoolPicker: View {
    @AppStorage private var value: Bool
    let off: String
    let on: String
    init(_ key: String, off: String, on: String) {
        _value = AppStorage(wrappedValue: false, key)
        self.off = off; self.on = on
    }
    var body: some View {
        Picker("", selection: $value) { Text(off).tag(false); Text(on).tag(true) }
            .labelsHidden().pickerStyle(.menu).fixedSize()
    }
}

struct SSlider: View {
    @AppStorage private var value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let minLabel: String?
    let maxLabel: String?
    let valueLabel: ((Double) -> String)?
    init(_ key: String, _ range: ClosedRange<Double>, step: Double? = nil, minLabel: String? = nil, maxLabel: String? = nil,
         valueLabel: ((Double) -> String)? = nil) {
        _value = AppStorage(wrappedValue: range.lowerBound, key)
        self.range = range; self.step = step; self.minLabel = minLabel; self.maxLabel = maxLabel; self.valueLabel = valueLabel
    }
    var body: some View {
        HStack(spacing: 6) {
            if let minLabel { Text(minLabel).font(.system(size: 10)).foregroundStyle(.secondary) }
            Group {
                if let step { Slider(value: $value, in: range, step: step) } else { Slider(value: $value, in: range) }
            }
            .controlSize(.small).frame(width: 170)
            if let maxLabel { Text(maxLabel).font(.system(size: 10)).foregroundStyle(.secondary) }
            if let valueLabel {
                Text(valueLabel(value)).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 46, alignment: .trailing)
            }
        }
    }
}

struct SColorWell: View {
    @AppStorage private var hex: String
    init(_ key: String) { _hex = AppStorage(wrappedValue: "#FF3B30", key) }
    var body: some View {
        ColorPicker("", selection: Binding(get: { Color(nsColor: NSColor(hex: hex)) },
                                           set: { hex = NSColor($0).hexString }), supportsOpacity: false)
            .labelsHidden()
    }
}

struct STextField: View {
    @AppStorage private var value: String
    let placeholder: String
    let width: CGFloat
    init(_ key: String, placeholder: String, width: CGFloat = 270) {
        _value = AppStorage(wrappedValue: "", key)
        self.placeholder = placeholder
        self.width = width
    }
    var body: some View {
        TextField("", text: $value, prompt: Text(placeholder))
            .textFieldStyle(.roundedBorder).labelsHidden().frame(width: width)
            .controlSize(.small)
    }
}

/// Link-style inline button (accent text) used in descriptions.
struct SLink: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Text(title).font(.system(size: 11)).foregroundStyle(Color.accentColor) }
            .buttonStyle(.plain)
    }
}

// MARK: - Shortcut recorder

/// Click, then press a key combo. Delete/Backspace clears; Esc cancels. Hover shows × to clear.
struct ShortcutRecorder: NSViewRepresentable {
    let action: AppAction
    func makeNSView(context: Context) -> RecorderButton { RecorderButton(action: action) }
    func updateNSView(_ v: RecorderButton, context: Context) { v.needsDisplay = true }
}

final class RecorderButton: NSView {
    let appAction: AppAction
    private var monitor: Any?
    private var recording = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    private var observer: Any?

    init(action: AppAction) {
        appAction = action
        super.init(frame: NSRect(x: 0, y: 0, width: 190, height: 26))
        observer = NotificationCenter.default.addObserver(forName: .lenscapShortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsDisplay = true }
        }
        setAccessibilityRole(.button)
        setAccessibilityLabel("Shortcut for \(action.title)")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 190, height: 26) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            if recording { stop() }
            if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        }
    }

    private var current: Shortcut? { HotkeyCenter.shared.shortcut(for: appAction) }
    private var clearRect: NSRect { NSRect(x: bounds.maxX - 21, y: (bounds.height - 14) / 2, width: 14, height: 14) }

    /// "⇧ ⌘ 4" – modifiers and key spaced like keycaps.
    static func spaced(_ s: Shortcut) -> String {
        let f = s.cocoaModifiers
        var parts: [String] = []
        if f.contains(.control) { parts.append("⌃") }
        if f.contains(.option) { parts.append("⌥") }
        if f.contains(.shift) { parts.append("⇧") }
        if f.contains(.command) { parts.append("⌘") }
        parts.append(s.keyString)
        return parts.joined(separator: " ")
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let sc = current
        let text: String
        let color: NSColor
        let font: NSFont
        if recording {
            (dark ? NSColor(white: 0.17, alpha: 1) : NSColor.white).setFill(); path.fill()
            NSColor.controlAccentColor.setStroke(); path.lineWidth = 2; path.stroke()
            text = "Type shortcut…"; color = .secondaryLabelColor; font = .systemFont(ofSize: 12)
        } else if let sc {
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow(); sh.shadowBlurRadius = 1.5; sh.shadowOffset = NSSize(width: 0, height: -0.5)
            sh.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.5 : 0.15); sh.set()
            (dark ? NSColor(white: 0.26, alpha: 1) : NSColor.white).setFill(); path.fill()
            NSGraphicsContext.restoreGraphicsState()
            text = RecorderButton.spaced(sc); color = .labelColor; font = .systemFont(ofSize: 13, weight: .semibold)
        } else {
            NSColor.labelColor.withAlphaComponent(hovering ? 0.1 : 0.06).setFill(); path.fill()
            text = "Record shortcut"; color = .secondaryLabelColor; font = .systemFont(ofSize: 12)
        }
        let s = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let sz = s.size()
        s.draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2))
        if sc != nil, !recording, hovering {
            NSColor.tertiaryLabelColor.setFill(); NSBezierPath(ovalIn: clearRect).fill()
            let x = NSBezierPath()
            let i = clearRect.insetBy(dx: 4.5, dy: 4.5)
            x.move(to: NSPoint(x: i.minX, y: i.minY)); x.line(to: NSPoint(x: i.maxX, y: i.maxY))
            x.move(to: NSPoint(x: i.minX, y: i.maxY)); x.line(to: NSPoint(x: i.maxX, y: i.minY))
            x.lineWidth = 1.4; NSColor.white.setStroke(); x.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if !recording, current != nil, clearRect.insetBy(dx: -3, dy: -3).contains(p) {
            HotkeyCenter.shared.set(nil, for: appAction)
            needsDisplay = true
            return
        }
        recording ? stop() : start()
    }

    private func start() {
        recording = true
        HotkeyCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self else { return e }
                if e.type == .leftMouseDown {
                    if e.window !== self.window || !self.bounds.contains(self.convert(e.locationInWindow, from: nil)) { self.stop() }
                    return e
                }
                if e.keyCode == 53 { self.stop(); return nil }
                if e.keyCode == 51 || e.keyCode == 117 { HotkeyCenter.shared.set(nil, for: self.appAction); self.stop(); return nil }
                let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
                let isF = (96...122).contains(Int(e.keyCode))
                guard !mods.isEmpty || isF else { NSSound.beep(); return nil }
                HotkeyCenter.shared.set(Shortcut(event: e), for: self.appAction)
                self.stop()
                return nil
            }
        }
    }

    private func stop() {
        recording = false
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        HotkeyCenter.shared.registerAll()
        needsDisplay = true
    }
}
