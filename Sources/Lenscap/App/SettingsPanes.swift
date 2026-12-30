import AppKit
import SwiftUI
import ServiceManagement

// MARK: - General

struct GeneralPane: View {
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var permission = ScreenCapturer.hasPermission
    @AppStorage(PrefKey.saveDirectory) private var saveDirectory = ""
    @AppStorage(PrefKey.playSound) private var playSound = true

    var body: some View {
        SPane("General") {
            SSection("App") {
                SRow("Launch at login") {
                    Toggle("", isOn: $launchAtLogin).toggleStyle(.switch).controlSize(.small).labelsHidden()
                        .onChange(of: launchAtLogin) { _, on in
                            do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                            catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                        }
                }
                SDivider()
                SToggleRow(title: "Show menu bar icon", description: "When hidden, open Lenscap again from Finder or Spotlight to reach Settings.",
                           key: PrefKey.showMenuBarIcon)
                SDivider()
                SRow("Screen Recording permission",
                     description: permission ? "Granted. Lenscap can capture your screen." : "Required for screenshots and recordings.") {
                    if permission {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.system(size: 16))
                    } else {
                        Button("Grant…") {
                            if !ScreenCapturer.requestPermission() { ScreenCapturer.openPermissionSettings() }
                            permission = ScreenCapturer.hasPermission
                        }.controlSize(.small)
                    }
                }
            }
            SSection("Capture") {
                SRow("Hide desktop icons while capturing") { SToggle(PrefKey.hideIconsWhileCapturing) }
                (Text("You can set a custom wallpaper to hide desktop icons in ").foregroundColor(.secondary)
                 + Text("wallpaper settings").foregroundColor(.accentColor)
                 + Text(".").foregroundColor(.secondary))
                    .font(.system(size: 11))
                    .onTapGesture { SettingsWindow.nav.pane = .wallpaper }
                    .padding(.horizontal, 12).padding(.bottom, 9).padding(.top, -6)
            }
            SSection("Sounds") {
                SRow("Play sounds") { SToggle(PrefKey.playSound) }
                SDivider()
                SRow("Shutter sound", disabled: !playSound) {
                    SStringPicker(PrefKey.shutterSound, [("Screen Capture", "System Default"), ("Grab", "Grab"),
                                                          ("Shutter", "Shutter"), ("Tink", "Tink"), ("Pop", "Pop")]) { name in
                        GeneralPane.preview(sound: name)
                    }
                }
            }
            SSection("Export") {
                SRow("Export location") {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(nsImage: GeneralPane.folderIcon(saveDirectory)).resizable().frame(width: 16, height: 16)
                            Text(URL(fileURLWithPath: (saveDirectory as NSString).expandingTildeInPath).lastPathComponent)
                                .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Button("Choose…") { chooseFolder() }.controlSize(.small)
                    }
                }
                Text("Set the default save location used when saving from the Quick Access Overlay, After Capture, and other Save actions across the app.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.bottom, 10).padding(.top, -2)
            }
            SSection("After Capture", description: "Decide what should happen after taking a screenshot or recording a video.") {
                AfterCaptureMatrix()
            }
        }
        .onAppear { permission = ScreenCapturer.hasPermission }
    }

    static func folderIcon(_ path: String) -> NSImage {
        let p = (path as NSString).expandingTildeInPath
        let img = NSWorkspace.shared.icon(forFile: p.isEmpty ? NSHomeDirectory() : p)
        img.size = NSSize(width: 16, height: 16)
        return img
    }

    static func preview(sound name: String) {
        let sys = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"
        let file: String
        switch name {
        case "Screen Capture": file = sys + "Screen Capture.aif"
        case "Grab": file = sys + "Grab.aif"
        case "Shutter": file = sys + "Shutter.aif"
        default: (NSSound(named: name) ?? NSSound(named: "Tink"))?.play(); return
        }
        NSSound(contentsOfFile: file, byReference: true)?.play()
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Choose"
        p.directoryURL = Prefs.saveDirectory
        if p.runModal() == .OK, let u = p.url { saveDirectory = u.path }
    }
}

struct AfterCaptureMatrix: View {
    private let rows: [(String, String?, String?)] = [
        ("Show Quick Access Overlay", PrefKey.afterShowQuickAccess, PrefKey.afterRecShowQuickAccess),
        ("Copy file to clipboard", PrefKey.afterCopy, PrefKey.afterRecCopy),
        ("Save", PrefKey.afterSave, PrefKey.afterRecSave),
        ("Upload & copy link", PrefKey.afterUpload, PrefKey.afterRecUpload),
        ("Open Annotate tool", PrefKey.afterOpenEditor, nil),
        ("Pin to the screen", PrefKey.afterPin, nil),
        ("Open Video Editor", nil, PrefKey.recOpenEditorAfter),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Action")
                Spacer()
                Text("Screenshot").frame(width: 96)
                Text("Recording").frame(width: 96)
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
            .padding(.horizontal, 12).frame(height: 34)
            ForEach(rows.indices, id: \.self) { i in
                SDivider()
                HStack {
                    Text(rows[i].0).font(.system(size: 13))
                    Spacer()
                    cell(rows[i].1).frame(width: 96)
                    cell(rows[i].2).frame(width: 96)
                }
                .padding(.horizontal, 12).frame(height: 34)
            }
        }
    }

    @ViewBuilder private func cell(_ key: String?) -> some View {
        if let key { SCheckbox(key) } else { Text("—").foregroundStyle(.tertiary) }
    }
}

struct SCheckbox: View {
    @AppStorage private var value: Bool
    init(_ key: String) { _value = AppStorage(wrappedValue: false, key) }
    var body: some View { Toggle("", isOn: $value).toggleStyle(.checkbox).labelsHidden() }
}

// MARK: - Shortcuts

struct ShortcutsPane: View {
    @State private var query = ""
    @State private var refresh = 0
    @State private var replaced = UserDefaults.standard.bool(forKey: "replacedSystemShortcuts")

    private func icon(_ s: AppAction.Section) -> String {
        switch s {
        case .general: return "gearshape.fill"
        case .screenshots: return "camera.fill"
        case .recording: return "video.fill"
        case .other: return "square.grid.2x2.fill"
        }
    }

    var body: some View {
        SPane("Shortcuts", accessory: {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 12))
                TextField("Search shortcuts", text: $query).textFieldStyle(.plain).font(.system(size: 13))
            }
            .padding(.horizontal, 9).frame(width: 240, height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
        }) {
            ForEach(AppAction.Section.allCases, id: \.self) { section in
                let actions = AppAction.allCases.filter {
                    $0.section == section && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query))
                }
                if !actions.isEmpty {
                    SSection(section.rawValue, icon: icon(section)) {
                        ForEach(actions.indices, id: \.self) { i in
                            if i > 0 { SDivider() }
                            SRow(actions[i].title) {
                                ShortcutRecorder(action: actions[i]).frame(width: 190, height: 26)
                            }
                        }
                    }
                }
            }
            .id(refresh)
            SSection("macOS Shortcuts") {
                SRow("Use ⇧⌘3, ⇧⌘4 and ⇧⌘5 for Lenscap",
                     description: "Turns off the built-in macOS screenshot shortcuts and assigns them to Fullscreen, Area and All-In-One.") {
                    Toggle("", isOn: $replaced).toggleStyle(.switch).controlSize(.small).labelsHidden()
                        .onChange(of: replaced) { _, v in HotkeyCenter.shared.replaceSystemShortcuts(v); refresh += 1 }
                }
            }
            if !HotkeyCenter.shared.failed.isEmpty {
                Label("Couldn't register: \(HotkeyCenter.shared.failed.map(\.title).joined(separator: ", ")). Another app may already use them.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
            HStack {
                Text("Click a field and press a key combination. Press ⌫ to clear, ⎋ to cancel.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Reset to Defaults") { HotkeyCenter.shared.resetDefaults(); replaced = false; refresh += 1 }
            }
        }
    }
}

// MARK: - Quick Access

struct QuickAccessPane: View {
    @AppStorage(PrefKey.qaAutoClose) private var autoClose = false

    var body: some View {
        SPane("Quick Access") {
            SSection("Appearance") {
                SRow("Position on screen") { SStringPicker(PrefKey.qaPosition, [("left", "Left"), ("right", "Right")]) }
                SDivider()
                SToggleRow(title: "Move to active screen", description: "Active screen is the screen where your cursor is pointing.",
                           key: PrefKey.qaMoveToActiveScreen)
                SDivider()
                SRow("Overlay size") { SSlider(PrefKey.qaSize, 150...400, step: 10) }
                SDivider()
                SToggleRow(title: "Show file info on hover", description: "Dimensions, duration and file size.", key: PrefKey.qaShowInfo)
            }
            SSection("Behavior") {
                SRow("Auto-close") { SToggle(PrefKey.qaAutoClose) }
                SDivider()
                SRow("Action", disabled: !autoClose) {
                    SStringPicker(PrefKey.qaAutoCloseAction, [("close", "Close"), ("saveAndClose", "Save and Close")])
                }
                SDivider()
                SRow("Interval", disabled: !autoClose) {
                    SDoublePicker(PrefKey.qaAutoCloseSeconds, [(5, "5 seconds"), (10, "10 seconds"), (15, "15 seconds"),
                                                              (30, "30 seconds"), (60, "1 minute"), (120, "2 minutes")])
                }
            }
            SCard {
                SToggleRow(title: "Close after dragging", description: "Hold ⌥ (option) to keep the item on the overlay after dragging.",
                           key: PrefKey.qaCloseAfterDragging)
                SDivider()
                SToggleRow(title: "Close after copying or saving", key: PrefKey.qaCloseAfterAction)
                SDivider()
                SToggleRow(title: "Close after uploading", key: PrefKey.qaCloseAfterUploading)
                SDivider()
                SRow("Save button behavior", description: "Press with ⌥ (option) to choose the destination.") {
                    SStringPicker(PrefKey.qaSaveBehavior, [("exportLocation", "Save to \u{201C}Export location\u{201D}"), ("ask", "Ask where to save")])
                }
            }
        }
    }
}

// MARK: - Wallpaper

struct WallpaperPane: View {
    @AppStorage(PrefKey.wallpaperMode) private var mode = "desktop"
    @AppStorage(PrefKey.wallpaperBuiltin) private var builtin = 0
    @AppStorage(PrefKey.wallpaperImagePath) private var imagePath = ""
    @State private var thumbs: [Int: NSImage] = [:]

    var body: some View {
        SPane("Wallpaper") {
            SSection("Desktop") {
                SRow("Wallpaper", description: "Used to hide desktop icons and as the background behind window screenshots.") {
                    SStringPicker(PrefKey.wallpaperMode, [("desktop", "Desktop wallpaper"), ("builtin", "Built-in"),
                                                          ("image", "Custom image"), ("color", "Color")])
                }
                if mode == "builtin" {
                    SDivider()
                    SBlock {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 10), count: 5), spacing: 10) {
                            ForEach(0..<Wallpapers.builtinCount, id: \.self) { i in
                                Button { builtin = i } label: {
                                    ZStack {
                                        if let t = thumbs[i] { Image(nsImage: t).resizable().aspectRatio(contentMode: .fill) }
                                        else { Color.primary.opacity(0.08) }
                                    }
                                    .frame(width: 96, height: 60)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(builtin == i ? Color.accentColor : .clear, lineWidth: 3).padding(-3))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
                if mode == "image" {
                    SDivider()
                    SRow("Image", description: imagePath.isEmpty ? "No image chosen" : (imagePath as NSString).abbreviatingWithTildeInPath) {
                        Button("Choose…") { chooseImage() }.controlSize(.small)
                    }
                }
                if mode == "color" {
                    SDivider()
                    SRow("Color") { SColorWell(PrefKey.wallpaperColor) }
                }
                SDivider()
                SToggleRow(title: "Update wallpaper when switching Spaces", key: PrefKey.wallpaperUpdateOnSpaces)
            }
            SSection("Preview") {
                SBlock {
                    HStack {
                        Spacer()
                        WindowTile(kind: .wallpaper, selected: false, width: 300).allowsHitTesting(false)
                        Spacer()
                    }
                }
            }
        }
        .onAppear { loadThumbs() }
        .onChange(of: mode) { _, _ in loadThumbs() }
    }

    private func loadThumbs() {
        guard mode == "builtin", thumbs.isEmpty else { return }
        for i in 0..<Wallpapers.builtinCount {
            if let cg = Wallpapers.builtin(i, size: CGSize(width: 192, height: 120)) {
                thumbs[i] = NSImage(cgImage: cg, size: NSSize(width: 96, height: 60))
            }
        }
    }

    private func chooseImage() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        if p.runModal() == .OK, let u = p.url { imagePath = u.path }
    }
}

/// Mini illustration of a window over a background (wallpaper / transparent / solid colour).
struct WindowTile: View {
    enum Kind { case wallpaper, transparent, color }
    let kind: Kind
    let selected: Bool
    var width: CGFloat = 96
    @AppStorage(PrefKey.windowBackgroundColor) private var colorHex = "#6E5BFF"
    @State private var wallpaper: NSImage?

    var body: some View {
        let h = width * 0.66
        ZStack {
            switch kind {
            case .wallpaper:
                if let wallpaper { Image(nsImage: wallpaper).resizable().aspectRatio(contentMode: .fill) }
                else { LinearGradient(colors: [Color(red: 0.36, green: 0.30, blue: 0.95), Color(red: 0.95, green: 0.45, blue: 0.55)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing) }
            case .transparent: Checkerboard()
            case .color: Color(nsColor: NSColor(hex: colorHex))
            }
            RoundedRectangle(cornerRadius: width * 0.05, style: .continuous)
                .fill(Color(white: 0.98))
                .overlay(alignment: .topLeading) {
                    HStack(spacing: width * 0.025) {
                        Circle().fill(Color(red: 1, green: 0.37, blue: 0.34))
                        Circle().fill(Color(red: 1, green: 0.74, blue: 0.18))
                        Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25))
                    }
                    .frame(height: width * 0.05).padding(width * 0.05)
                }
                .frame(width: width * 0.62, height: h * 0.55)
                .shadow(color: .black.opacity(0.25), radius: width * 0.04, y: width * 0.015)
        }
        .frame(width: width, height: h)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: selected ? 3 : 0.5).padding(-3))
        .onAppear {
            if kind == .wallpaper, let s = NSScreen.main, let cg = Wallpapers.current(for: s) {
                wallpaper = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
    }
}

struct Checkerboard: View {
    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = 6
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.97)))
            for y in stride(from: 0, to: size.height, by: s) {
                for x in stride(from: 0, to: size.width, by: s) where (Int(x / s) + Int(y / s)) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(Color(white: 0.86)))
                }
            }
        }
    }
}

// MARK: - Screenshots

struct ScreenshotsPane: View {
    @AppStorage(PrefKey.imageFormat) private var format = "png"
    @AppStorage(PrefKey.windowBackground) private var windowBackground = 1
    @AppStorage(PrefKey.crosshairMode) private var crosshairMode = "always"
    @AppStorage(PrefKey.showCrosshair) private var showCrosshair = true

    var body: some View {
        SPane("Screenshots") {
            SSection("Output") {
                SRow("File format") { SStringPicker(PrefKey.imageFormat, [("png", "PNG"), ("jpg", "JPEG"), ("tiff", "TIFF")]) }
                if format == "jpg" {
                    SDivider()
                    SRow("JPEG quality") { SSlider(PrefKey.jpegQuality, 0.3...1, minLabel: "Low", maxLabel: "High") }
                }
            }
            SCard {
                SToggleRow(title: "Convert to sRGB profile", key: PrefKey.convertToSRGB)
                SDivider()
                SToggleRow(title: "Scale Retina screenshots to 1x", key: PrefKey.retinaDownscale)
                SDivider()
                SToggleRow(title: "Add 1px border to all screenshots", key: PrefKey.addBorder)
            }
            SCard {
                SRow("Background preset",
                     description: "Apply a Background tool preset to all screenshots. You can create presets in Annotate. Hold ⇧ while capturing a screenshot to skip it.") {
                    SStringPicker(PrefKey.backgroundPreset, [("", "None")] + Hub.backgroundPresetNames().map { ($0, $0) })
                }
            }
            SSection("Capture") {
                SRow("Self-Timer interval") {
                    SIntPicker(PrefKey.timerSeconds, [3, 5, 10, 15, 20, 30].map { ($0, "\($0) Seconds") })
                }
                SDivider()
                SToggleRow(title: "Show cursor on screenshots", description: "This works in Fullscreen and Self-Timer modes only.", key: PrefKey.showCursor)
                SDivider()
                SToggleRow(title: "Freeze screen when taking a screenshot", key: PrefKey.freezeScreen)
                SDivider()
                SToggleRow(title: "Hide desktop icons in screenshots", description: "Captures leave out Finder's desktop icons.",
                           key: PrefKey.hideIconsInScreenshots)
            }
            SSection("Window Screenshots") {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Background").font(.system(size: 13))
                        (Text("Hold ⇧ (shift) while taking a screenshot to get a transparent background. You can customize the wallpaper in ").foregroundColor(.secondary)
                         + Text("wallpaper settings").foregroundColor(.accentColor) + Text(".").foregroundColor(.secondary))
                            .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                            .onTapGesture { SettingsWindow.nav.pane = .wallpaper }
                    }
                    Spacer(minLength: 4)
                    tile(.wallpaper, value: 1, label: "With wallpaper")
                    tile(.transparent, value: 0, label: "Transparent")
                    tile(.color, value: 2, label: "Color")
                }
                .padding(12)
                if windowBackground == 2 {
                    SDivider()
                    SRow("Background color") { SColorWell(PrefKey.windowBackgroundColor) }
                }
                SDivider()
                SRow("Padding", disabled: windowBackground == 0) {
                    SSlider(PrefKey.windowPadding, 0...160, step: 8, valueLabel: { "\(Int($0)) pt" })
                }
                SDivider()
                SToggleRow(title: "Capture window shadow", key: PrefKey.windowShadow)
            }
            HStack {
                Spacer()
                Button("Reset Defaults") {
                    for k in [PrefKey.windowBackground, PrefKey.windowPadding, PrefKey.windowShadow, PrefKey.windowBackgroundColor] {
                        UserDefaults.standard.removeObject(forKey: k)
                    }
                }
            }
            .padding(.top, -12)
            SSection("Crosshair") {
                SRow("Crosshair Mode") {
                    SStringPicker(PrefKey.crosshairMode, [("disabled", "Disabled"), ("always", "Always enabled")]) { v in
                        showCrosshair = (v != "disabled")
                    }
                }
                SDivider()
                SToggleRow(title: "Show magnifier",
                           description: crosshairMode == "disabled" ? "To enable the magnifier, turn on Crosshair Mode first." : "Shows a zoomed view with pixel coordinates and color.",
                           key: PrefKey.showMagnifier, disabled: crosshairMode == "disabled")
            }
        }
    }

    private func tile(_ kind: WindowTile.Kind, value: Int, label: String) -> some View {
        Button { windowBackground = value } label: {
            VStack(spacing: 6) {
                WindowTile(kind: kind, selected: windowBackground == value, width: 84)
                Text(label).font(.system(size: 11)).foregroundStyle(windowBackground == value ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Screen Recording

struct RecordingPane: View {
    @AppStorage(PrefKey.recShowClicks) private var clicks = true
    @AppStorage(PrefKey.recShowKeystrokes) private var keys = false
    @AppStorage(PrefKey.recShowCountdown) private var countdown = true
    @AppStorage(PrefKey.recCamera) private var camera = false
    @AppStorage(PrefKey.recRetina) private var retina = true
    @State private var clickSheet = false
    @State private var keySheet = false

    var body: some View {
        SPane("Screen Recording") {
            SSection("General") {
                SToggleRow(title: "Show controls while recording", key: PrefKey.recShowControls)
                SDivider()
                SToggleRow(title: "Remember last selection", key: PrefKey.recRememberSelection)
                SDivider()
                SToggleRow(title: "Display recording time in menu bar", key: PrefKey.recMenuBarTimer)
                SDivider()
                SToggleRow(title: "Dim screen while recording", key: PrefKey.recDimScreen)
                SDivider()
                SRow("Show countdown") {
                    HStack(spacing: 8) {
                        if countdown { SIntPicker(PrefKey.recCountdown, [1, 2, 3, 5, 10].map { ($0, "\($0) s") }) }
                        SToggle(PrefKey.recShowCountdown)
                    }
                }
                SDivider()
                SToggleRow(title: "\u{201C}Do Not Disturb\u{201D} while recording",
                           description: "Runs your Shortcut named \u{201C}Turn On Do Not Disturb\u{201D} (and \u{201C}Turn Off…\u{201D} afterwards).",
                           key: PrefKey.recDoNotDisturb)
                SDivider()
                SToggleRow(title: "Hide desktop icons while recording", key: PrefKey.recHideDesktopIcons)
                SDivider()
                SToggleRow(title: "Open Video Editor after recording", key: PrefKey.recOpenEditorAfter)
            }
            SSection("Cursor") {
                SToggleRow(title: "Show cursor", key: PrefKey.recShowCursor)
                SDivider()
                SRow("Highlight clicks") {
                    HStack(spacing: 8) {
                        Button("Options…") { clickSheet = true }.controlSize(.small).disabled(!clicks)
                        SToggle(PrefKey.recShowClicks)
                    }
                }
            }
            SSection("Keystrokes") {
                SRow("Show keystrokes", description: "Needs Accessibility permission.") {
                    HStack(spacing: 8) {
                        Button("Options…") { keySheet = true }.controlSize(.small).disabled(!keys)
                        SToggle(PrefKey.recShowKeystrokes)
                    }
                }
            }
            SSection("Camera") {
                SToggleRow(title: "Show camera", key: PrefKey.recCamera)
                if camera {
                    SDivider()
                    SRow("Shape") { SStringPicker(PrefKey.recCameraShape, [("circle", "Circle"), ("rounded", "Rounded"), ("square", "Square")]) }
                    SDivider()
                    SRow("Size") { SSlider(PrefKey.recCameraSize, 100...400, step: 10, valueLabel: { "\(Int($0))" }) }
                    SDivider()
                    SRow("Position") {
                        SStringPicker(PrefKey.recCameraPosition, [("bottomRight", "Bottom right"), ("bottomLeft", "Bottom left"),
                                                                  ("topRight", "Top right"), ("topLeft", "Top left")])
                    }
                }
            }
            SSection("Video") {
                SRow("Frame rate") { SIntPicker(PrefKey.recFPS, [24, 30, 60].map { ($0, "\($0) fps") }) }
                SDivider()
                SRow("Max resolution", description: "Set a maximum resolution to reduce file size and upload time.") {
                    SStringPicker(PrefKey.recMaxResolution, [("original", "Original"), ("2160", "4K (2160p)"), ("1440", "1440p"),
                                                             ("1080", "1080p"), ("720", "720p")])
                }
                SDivider()
                SRow("Scale Retina videos to 1x") {
                    Toggle("", isOn: Binding(get: { !retina }, set: { retina = !$0 })).toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                SDivider()
                SRow("Quality") { SIntPicker(PrefKey.recQuality, [(0, "Low"), (1, "Medium"), (2, "High")]) }
            }
            SSection("Audio") {
                SToggleRow(title: "Record microphone", key: PrefKey.recMic)
                SDivider()
                SToggleRow(title: "Record audio in mono", key: PrefKey.recAudioMono)
                SDivider()
                SToggleRow(title: "Record system audio", description: "Enable this option to record sound that comes from other applications.",
                           key: PrefKey.recSystemAudio)
                SDivider()
                SRow("Audio tracks", description: "Choose separate tracks to edit the microphone and system audio independently in video editing software.") {
                    SBoolPicker(PrefKey.recAudioSeparateTracks, off: "Single track", on: "Separate tracks")
                }
            }
            SSection("GIF") {
                SRow("Frame rate") { SIntPicker(PrefKey.gifFPS, [10, 15, 20, 25, 30].map { ($0, "\($0) fps") }) }
                SDivider()
                SRow("Resolution") {
                    SIntPicker(PrefKey.gifMaxWidth, [480, 640, 800, 960, 1280, 1920].map { ($0, "\($0) x auto\($0 == 800 ? " (default)" : "")") })
                }
                SDivider()
                SToggleRow(title: "Optimize GIFs", key: PrefKey.gifOptimize)
                SDivider()
                SRow("Quality") { SSlider(PrefKey.gifQuality, 0.1...1, minLabel: "Low", maxLabel: "High") }
            }
        }
        .sheet(isPresented: $clickSheet) { ClickOptionsSheet() }
        .sheet(isPresented: $keySheet) { KeystrokeOptionsSheet() }
    }
}

struct SheetFrame<Content: View>: View {
    let title: String
    let content: Content
    @Environment(\.dismiss) private var dismiss
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 13, weight: .semibold))
            SCard { content }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 440)
    }
}

struct ClickOptionsSheet: View {
    var body: some View {
        SheetFrame("Highlight Clicks") {
            SRow("Color") { SColorWell(PrefKey.recClickColor) }
            SDivider()
            SRow("Size") { SSlider(PrefKey.recClickSize, 20...80, step: 2, valueLabel: { "\(Int($0))" }) }
            SDivider()
            SRow("Style") { SBoolPicker(PrefKey.recClickFilled, off: "Outline", on: "Filled") }
            SDivider()
            SToggleRow(title: "Ripple animation", key: PrefKey.recClickAnimation)
        }
    }
}

struct KeystrokeOptionsSheet: View {
    var body: some View {
        SheetFrame("Show Keystrokes") {
            SRow("Position") { SStringPicker(PrefKey.recKeystrokesPosition, [("bottom", "Bottom"), ("top", "Top")]) }
            SDivider()
            SRow("Size") { SSlider(PrefKey.recKeystrokesSize, 18...64, step: 2, valueLabel: { "\(Int($0)) pt" }) }
            SDivider()
            SRow("Style") { SBoolPicker(PrefKey.recKeystrokesDark, off: "Light", on: "Dark") }
            SDivider()
            SToggleRow(title: "Only shortcuts with ⌘ ⌃ ⌥", key: PrefKey.recKeystrokesCommandOnly)
        }
    }
}

// MARK: - Annotate

struct AnnotatePane: View {
    var body: some View {
        SPane("Annotate") {
            SSection("Tools") {
                SToggleRow(title: "Inverse arrow direction", description: "Press ⌥ (option) when drawing to invert the behavior.", key: PrefKey.annoInverseArrow)
                SDivider()
                SToggleRow(title: "Smooth drawing", key: PrefKey.annoSmoothDrawing)
                SDivider()
                SToggleRow(title: "Smart highlighter size", description: "Match the highlighter height to the text under it.", key: PrefKey.highlighterSmartSize)
                SDivider()
                SToggleRow(title: "Remember if background tool was opened", key: PrefKey.annoRememberBackground)
                SDivider()
                SToggleRow(title: "Draw shadow on objects", key: PrefKey.annoShadowOnObjects)
                SDivider()
                SToggleRow(title: "Automatically expand canvas", description: "Ensures all annotations fit by dynamically resizing the canvas.",
                           key: PrefKey.annoAutoExpandCanvas)
            }
            SSection("Window") {
                SToggleRow(title: "Always on top", key: PrefKey.annoAlwaysOnTop)
                SDivider()
                SToggleRow(title: "Show Dock icon", key: PrefKey.annoShowDockIcon)
            }
            SSection("Accessibility") {
                SToggleRow(title: "Show color names", key: PrefKey.annoShowColorNames)
            }
        }
    }
}

// MARK: - Uploads

struct UploadsPane: View {
    @AppStorage(PrefKey.uploadKind) private var kind = "none"
    @AppStorage(PrefKey.uploadHTTPMethod) private var method = "PUT"
    @State private var secret = UploadKeychain.get(UploadKeychain.s3Secret) ?? ""
    @State private var auth = UploadKeychain.get(UploadKeychain.httpAuthHeader) ?? ""
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        SPane("Uploads") {
            SSection("Destination", description: "Upload captures to your own server or storage bucket and copy a share link.") {
                SRow("Upload to") {
                    SStringPicker(PrefKey.uploadKind, [("none", "None"), ("http", "Custom HTTP endpoint"), ("s3", "S3-compatible bucket")])
                }
            }
            if kind == "http" {
                SSection("HTTP Endpoint") {
                    SRow("URL") { STextField(PrefKey.uploadHTTPURL, placeholder: "https://example.com/upload") }
                    SDivider()
                    SRow("Method") { SStringPicker(PrefKey.uploadHTTPMethod, [("PUT", "PUT (raw body)"), ("POST", "POST (multipart)")]) }
                    if method == "POST" {
                        SDivider()
                        SRow("File field name") { STextField(PrefKey.uploadHTTPField, placeholder: "file", width: 160) }
                    }
                    SDivider()
                    SRow("Authorization header", description: "Stored in your Keychain.") {
                        SecureField("", text: $auth, prompt: Text("Bearer …")).textFieldStyle(.roundedBorder).frame(width: 270).controlSize(.small)
                            .onChange(of: auth) { _, v in UploadKeychain.set(v, for: UploadKeychain.httpAuthHeader) }
                    }
                    SDivider()
                    SRow("Link in response", description: "JSON key holding the link. Leave empty to use the response body or upload URL.") {
                        STextField(PrefKey.uploadHTTPResponseKey, placeholder: "url", width: 160)
                    }
                }
            }
            if kind == "s3" {
                SSection("S3-Compatible Bucket", description: "Works with AWS S3, Cloudflare R2, Backblaze B2, MinIO and others.") {
                    SRow("Endpoint") { STextField(PrefKey.uploadS3Endpoint, placeholder: "https://s3.us-east-1.amazonaws.com") }
                    SDivider()
                    SRow("Region") { STextField(PrefKey.uploadS3Region, placeholder: "us-east-1", width: 160) }
                    SDivider()
                    SRow("Bucket") { STextField(PrefKey.uploadS3Bucket, placeholder: "my-captures", width: 200) }
                    SDivider()
                    SRow("Folder prefix") { STextField(PrefKey.uploadS3Prefix, placeholder: "screenshots/", width: 200) }
                    SDivider()
                    SRow("Access key ID") { STextField(PrefKey.uploadS3AccessKey, placeholder: "AKIA…") }
                    SDivider()
                    SRow("Secret access key", description: "Stored in your Keychain.") {
                        SecureField("", text: $secret, prompt: Text("Secret")).textFieldStyle(.roundedBorder).frame(width: 270).controlSize(.small)
                            .onChange(of: secret) { _, v in UploadKeychain.set(v, for: UploadKeychain.s3Secret) }
                    }
                    SDivider()
                    SRow("Public URL base", description: "Custom domain for share links, e.g. https://shots.example.com") {
                        STextField(PrefKey.uploadS3PublicBase, placeholder: "https://…")
                    }
                    SDivider()
                    SToggleRow(title: "Path-style addressing", key: PrefKey.uploadS3PathStyle)
                }
            }
            SSection("Options") {
                SToggleRow(title: "Random file names", description: "Hide the original file name in share links.", key: PrefKey.uploadRandomNames)
                SDivider()
                SToggleRow(title: "Close overlay after uploading", key: PrefKey.qaCloseAfterUploading)
            }
            HStack(spacing: 10) {
                if let testResult {
                    Text(testResult).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                }
                Spacer()
                if testing { ProgressView().controlSize(.small) }
                Button("Test Upload") { runTest() }.disabled(kind == "none" || testing)
            }
        }
    }

    private func runTest() {
        guard let ctx = ImageUtil.context(width: 240, height: 120) else { return }
        ctx.setFillColor(NSColor.systemIndigo.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
        guard let img = ctx.makeImage() else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Lenscap Upload Test.png")
        Output.write(img, to: url)
        testing = true
        testResult = "Uploading…"
        Hub.upload(url) { link in
            testing = false
            testResult = link.map { "Uploaded: \($0.absoluteString)" } ?? "Upload failed. Check the settings above."
        }
    }
}

// MARK: - Advanced

struct AdvancedPane: View {
    @State private var formatSheet = false
    @AppStorage(PrefKey.fileNameFormat) private var format = "Lenscap %y-%m-%d at %H.%M.%S"

    private let languages: [(String, String)] = [
        ("auto", "Automatically Detect Language"), ("en-US", "English"), ("es-ES", "Spanish"), ("fr-FR", "French"),
        ("de-DE", "German"), ("it-IT", "Italian"), ("pt-BR", "Portuguese"), ("ru-RU", "Russian"), ("uk-UA", "Ukrainian"),
        ("zh-Hans", "Chinese (Simplified)"), ("zh-Hant", "Chinese (Traditional)"), ("ja-JP", "Japanese"), ("ko-KR", "Korean"),
        ("ar-SA", "Arabic"), ("th-TH", "Thai"), ("vi-VT", "Vietnamese"),
    ]

    var body: some View {
        SPane("Advanced") {
            SSection("File Name") {
                SToggleRow(title: "Ask for name after every capture", key: PrefKey.askForName)
                SDivider()
                SRow("File name format", description: FileNameFormat.preview(format)) {
                    Button("Customize…") { formatSheet = true }.controlSize(.small)
                }
                SDivider()
                SToggleRow(title: "Add \u{201C}@2x\u{201D} suffix to Retina screenshots",
                           description: "This option improves compatibility with displaying Retina screenshots in third-party apps.",
                           key: PrefKey.retinaSuffix)
            }
            SSection("Clipboard") {
                SRow("Copy to clipboard", description: "Adjust this option if you've encountered any issues with pasting from clipboard or clipboard managers.") {
                    SStringPicker(PrefKey.clipboardMode, [("fileAndImage", "File & Image (default)"), ("file", "File"), ("image", "Image")])
                }
            }
            SSection("Capture History") {
                SRow("Keep history", description: "You can restore old files with \u{201C}Capture History\u{201D} in the menu bar.") {
                    HStack(spacing: 8) {
                        SIntPicker(PrefKey.historyDays, [(0, "Never"), (1, "1 day"), (3, "3 days"), (7, "1 week"), (14, "2 weeks"), (30, "1 month")])
                        Button("Open History") { HistoryWindow.show() }.controlSize(.small)
                    }
                }
            }
            SSection("Text Recognition") {
                SRow("Language") { SStringPicker(PrefKey.ocrLanguage, languages) }
                SDivider()
                SToggleRow(title: "Keep line breaks", key: PrefKey.ocrKeepLineBreaks)
                SDivider()
                SToggleRow(title: "Detect links", key: PrefKey.ocrDetectLinks)
            }
            SSection("All-In-One") {
                SToggleRow(title: "Remember last selection", key: PrefKey.allInOneRememberSelection)
            }
            SSection("Pinned Screenshots") {
                SToggleRow(title: "Rounded corners", key: PrefKey.pinRoundedCorners)
                SDivider()
                SToggleRow(title: "Shadow", key: PrefKey.pinShadow)
                SDivider()
                SToggleRow(title: "Border", key: PrefKey.pinBorder)
            }
            SSection("API") {
                SToggleRow(title: "Allow URL scheme API",
                           description: "Lets other apps and scripts control Lenscap, e.g. lenscap://capture-area, lenscap://capture-fullscreen, lenscap://record-screen, lenscap://open-history, lenscap://pin?filepath=…",
                           key: PrefKey.urlSchemeEnabled)
            }
        }
        .sheet(isPresented: $formatSheet) { FileNameFormatSheet() }
    }
}

/// Token expansion shared by the preview and (optionally) by Output when building names.
enum FileNameFormat {
    static let defaultFormat = "Lenscap %y-%m-%d at %H.%M.%S"
    static let tokens: [(String, String)] = [
        ("Year", "%y"), ("Month (numeric)", "%m"), ("Month (name)", "%n"), ("Day", "%d"), ("Day of week", "%w"),
        ("Window title", "%t"), ("App name", "%a"), ("Hour", "%H"), ("Minutes", "%M"), ("Seconds", "%S"),
        ("AM/PM", "%p"), ("Random characters", "%r"), ("Auto-increment", "%i"),
    ]

    static func expand(_ format: String, date: Date = Date(), utc: Bool = Prefs.bool(PrefKey.fileNameUTC),
                       removeIllegal: Bool = Prefs.bool(PrefKey.fileNameRemoveIllegal),
                       windowTitle: String = "Window", appName: String = "App", counter: Int = max(1, Prefs.int(PrefKey.fileNameCounter))) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = utc ? TimeZone(identifier: "UTC") : .current
        func d(_ p: String) -> String { f.dateFormat = p; return f.string(from: date) }
        let rnd = String((0..<6).map { _ in "abcdefghijkmnpqrstuvwxyz23456789".randomElement()! })
        let map: [String: String] = ["%y": d("yyyy"), "%m": d("MM"), "%n": d("MMMM"), "%d": d("dd"), "%w": d("EEEE"),
                                     "%t": windowTitle, "%a": appName, "%H": d("HH"), "%M": d("mm"), "%S": d("ss"),
                                     "%p": d("a"), "%r": rnd, "%i": String(counter)]
        var out = ""
        var i = format.startIndex
        while i < format.endIndex {
            if format[i] == "%", format.index(after: i) < format.endIndex {
                let tok = String(format[i...format.index(after: i)])
                if let v = map[tok] { out += v; i = format.index(i, offsetBy: 2); continue }
            }
            out.append(format[i]); i = format.index(after: i)
        }
        if removeIllegal { out = out.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: "-") }
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func preview(_ format: String) -> String { "Preview: " + expand(format) }
}

struct FileNameFormatSheet: View {
    @AppStorage(PrefKey.fileNameFormat) private var stored = FileNameFormat.defaultFormat
    @AppStorage(PrefKey.fileNameRemoveIllegal) private var removeIllegal = true
    @AppStorage(PrefKey.fileNameUTC) private var utc = false
    @State private var draft = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Type text and click elements to create a custom format:").font(.system(size: 13))
            TextField("", text: $draft).textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced))
            HStack(spacing: 6) {
                Text("Preview:").font(.system(size: 12, weight: .medium))
                Text(FileNameFormat.expand(draft, utc: utc, removeIllegal: removeIllegal)).font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                let half = (FileNameFormat.tokens.count + 1) / 2
                ForEach(0..<half, id: \.self) { r in
                    GridRow {
                        chipCell(FileNameFormat.tokens[r])
                        if r + half < FileNameFormat.tokens.count { chipCell(FileNameFormat.tokens[r + half]) } else { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
            Toggle("Remove illegal characters", isOn: $removeIllegal).toggleStyle(.checkbox)
            Toggle("Use UTC time zone", isOn: $utc).toggleStyle(.checkbox)
            HStack {
                Button("Restore Defaults") { draft = FileNameFormat.defaultFormat }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("OK") { stored = draft.isEmpty ? FileNameFormat.defaultFormat : draft; dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { draft = stored }
    }

    private func chipCell(_ t: (String, String)) -> some View {
        HStack {
            Text(t.0 + ":").font(.system(size: 12)).frame(width: 130, alignment: .trailing)
            Button { draft += t.1 } label: {
                Text(t.1).font(.system(size: 12, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 10).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.22)))
            }
            .buttonStyle(.plain)
            .help("Insert \(t.0.lowercased())")
        }
    }
}

// MARK: - About

struct AboutPane: View {
    @State private var permission = ScreenCapturer.hasPermission
    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage ?? NSImage()).resizable().frame(width: 112, height: 112)
            Text("Lenscap").font(.system(size: 22, weight: .bold))
            Text("Version \(SettingsInfo.version)").font(.system(size: 12)).foregroundStyle(.secondary)
            Text("Screenshots, screen recordings, annotation, text recognition and pinning, built natively for macOS. Everything stays on this Mac unless you set up uploads.")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
                .padding(.top, 4)
            HStack(spacing: 10) {
                Button("Open Project Folder") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/Projects/Lenscap"))
                }
                Button(permission ? "Permissions ✓" : "Check Permissions") {
                    if !ScreenCapturer.requestPermission() { ScreenCapturer.openPermissionSettings() }
                    permission = ScreenCapturer.hasPermission
                }
                Button("Shortcuts") { SettingsWindow.nav.pane = .shortcuts }
            }
            .padding(.top, 10)
            Spacer()
            Text("Made for Sina").font(.system(size: 11)).foregroundStyle(.tertiary).padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
