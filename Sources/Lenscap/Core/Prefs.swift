import AppKit

/// All user-configurable settings. Keys are plain strings so SwiftUI `@AppStorage(PrefKey.x)` can bind to them.
enum PrefKey {
    // Output
    static let saveDirectory = "saveDirectory"            // String path
    static let imageFormat = "imageFormat"                // "png" | "jpg"
    static let jpegQuality = "jpegQuality"                // Double 0...1
    static let fileNamePrefix = "fileNamePrefix"          // String
    static let retinaDownscale = "retinaDownscale"        // Bool: save @1x
    // After capture
    static let afterShowQuickAccess = "afterShowQuickAccess"
    static let afterCopy = "afterCopy"
    static let afterSave = "afterSave"
    static let afterOpenEditor = "afterOpenEditor"
    static let afterPin = "afterPin"
    static let playSound = "playSound"
    // Capture
    static let showCursor = "showCursor"
    static let freezeScreen = "freezeScreen"
    static let showMagnifier = "showMagnifier"
    static let showCrosshair = "showCrosshair"
    static let timerSeconds = "timerSeconds"              // Int
    static let lastAreaRect = "lastAreaRect"              // String NSStringFromRect (global Cocoa coords)
    // Window capture
    static let windowShadow = "windowShadow"              // Bool
    static let windowBackground = "windowBackground"      // Int 0 none, 1 wallpaper, 2 solid color
    static let windowBackgroundColor = "windowBackgroundColor" // hex string
    static let windowPadding = "windowPadding"            // Double points
    // Quick access overlay
    static let qaPosition = "qaPosition"                  // "left" | "right"
    static let qaAutoClose = "qaAutoClose"                // Bool
    static let qaAutoCloseSeconds = "qaAutoCloseSeconds"  // Double
    static let qaSize = "qaSize"                          // Double (thumbnail width)
    static let qaCloseAfterAction = "qaCloseAfterAction"  // Bool (close after copy/save/drag)
    // Recording
    static let recFPS = "recFPS"                          // Int
    static let recQuality = "recQuality"                  // Int 0 low,1 medium,2 high
    static let recRetina = "recRetina"                    // Bool full resolution
    static let recMic = "recMic"                          // Bool
    static let recSystemAudio = "recSystemAudio"          // Bool
    static let recShowCursor = "recShowCursor"            // Bool
    static let recShowClicks = "recShowClicks"            // Bool
    static let recClickColor = "recClickColor"            // hex
    static let recClickSize = "recClickSize"              // Double
    static let recClickFilled = "recClickFilled"          // Bool
    static let recShowKeystrokes = "recShowKeystrokes"    // Bool
    static let recKeystrokesCommandOnly = "recKeystrokesCommandOnly" // Bool
    static let recKeystrokesDark = "recKeystrokesDark"    // Bool
    static let recKeystrokesPosition = "recKeystrokesPosition" // "bottom" | "top"
    static let recCamera = "recCamera"                    // Bool
    static let recCameraShape = "recCameraShape"          // "circle" | "rounded" | "square"
    static let recCameraSize = "recCameraSize"            // Double
    static let recHideDesktopIcons = "recHideDesktopIcons" // Bool
    static let recDoNotDisturb = "recDoNotDisturb"        // Bool
    static let recMenuBarTimer = "recMenuBarTimer"        // Bool
    static let recCountdown = "recCountdown"              // Int seconds before recording starts
    static let gifFPS = "gifFPS"                          // Int
    static let gifMaxWidth = "gifMaxWidth"                // Int
    static let recOpenEditorAfter = "recOpenEditorAfter"  // Bool
    // History
    static let historyDays = "historyDays"                // Int (0 = off)
    // Desktop
    static let hideDesktopIcons = "hideDesktopIcons"      // Bool (persistent toggle state)
    // ---- v2 settings ----
    // General
    static let showMenuBarIcon = "showMenuBarIcon"              // Bool
    static let hideIconsWhileCapturing = "hideIconsWhileCapturing" // Bool
    static let shutterSound = "shutterSound"                    // "Screen Capture" | "Grab" | "Shutter" | "Tink" | "Pop"
    static let afterUpload = "afterUpload"                      // Bool (screenshot column)
    static let afterRecShowQuickAccess = "afterRecShowQuickAccess"
    static let afterRecCopy = "afterRecCopy"
    static let afterRecSave = "afterRecSave"
    static let afterRecUpload = "afterRecUpload"
    // Quick Access
    static let qaMoveToActiveScreen = "qaMoveToActiveScreen"    // Bool
    static let qaAutoCloseAction = "qaAutoCloseAction"          // "close" | "saveAndClose"
    static let qaCloseAfterDragging = "qaCloseAfterDragging"    // Bool (hold ⌥ to keep)
    static let qaCloseAfterUploading = "qaCloseAfterUploading"  // Bool
    static let qaSaveBehavior = "qaSaveBehavior"                // "exportLocation" | "ask"
    // Wallpaper (used to hide desktop icons and behind window screenshots)
    static let wallpaperMode = "wallpaperMode"                  // "desktop" | "builtin" | "image" | "color"
    static let wallpaperBuiltin = "wallpaperBuiltin"            // Int index into generated wallpapers
    static let wallpaperImagePath = "wallpaperImagePath"        // String
    static let wallpaperColor = "wallpaperColor"                // hex
    static let wallpaperUpdateOnSpaces = "wallpaperUpdateOnSpaces" // Bool
    // Screenshots
    static let convertToSRGB = "convertToSRGB"                  // Bool
    static let addBorder = "addBorder"                          // Bool (1px border)
    static let backgroundPreset = "backgroundPreset"            // String: Annotate background preset name, "" = none (hold ⇧ to skip)
    static let crosshairMode = "crosshairMode"                  // "disabled" | "always"
    // Recording
    static let recShowControls = "recShowControls"              // Bool
    static let recRememberSelection = "recRememberSelection"    // Bool
    static let recLastRect = "recLastRect"                      // String NSStringFromRect
    static let recDimScreen = "recDimScreen"                    // Bool
    static let recShowCountdown = "recShowCountdown"            // Bool
    static let recMaxResolution = "recMaxResolution"            // "original" | "2160" | "1440" | "1080" | "720"
    static let recAudioMono = "recAudioMono"                    // Bool
    static let recAudioSeparateTracks = "recAudioSeparateTracks" // Bool
    static let recClickAnimation = "recClickAnimation"          // Bool (ripple animation)
    static let recKeystrokesSize = "recKeystrokesSize"          // Double font size
    static let recCameraPosition = "recCameraPosition"          // "bottomRight" | "bottomLeft" | "topRight" | "topLeft"
    static let recCameraDevice = "recCameraDevice"              // String uniqueID, "" = default
    static let recMicDevice = "recMicDevice"                    // String uniqueID, "" = default
    static let gifOptimize = "gifOptimize"                      // Bool
    static let gifQuality = "gifQuality"                        // Double 0...1
    // Annotate
    static let annoInverseArrow = "annoInverseArrow"
    static let annoSmoothDrawing = "annoSmoothDrawing"
    static let annoRememberBackground = "annoRememberBackground"
    static let annoShadowOnObjects = "annoShadowOnObjects"
    static let annoAutoExpandCanvas = "annoAutoExpandCanvas"
    static let annoAlwaysOnTop = "annoAlwaysOnTop"
    static let annoShowDockIcon = "annoShowDockIcon"
    static let annoShowColorNames = "annoShowColorNames"
    // Advanced
    static let askForName = "askForName"                        // Bool
    static let fileNameFormat = "fileNameFormat"                // tokens: %y %m %n %d %w %t %a %H %M %S %p %r %i
    static let fileNameRemoveIllegal = "fileNameRemoveIllegal"  // Bool
    static let fileNameUTC = "fileNameUTC"                      // Bool
    static let fileNameCounter = "fileNameCounter"              // Int (for %i)
    static let retinaSuffix = "retinaSuffix"                    // Bool add "@2x"
    static let clipboardMode = "clipboardMode"                  // "fileAndImage" | "file" | "image"
    static let ocrLanguage = "ocrLanguage"                      // "auto" or BCP-47 code
    static let ocrKeepLineBreaks = "ocrKeepLineBreaks"          // Bool
    static let ocrDetectLinks = "ocrDetectLinks"                // Bool
    static let allInOneRememberSelection = "allInOneRememberSelection" // Bool
    static let pinRoundedCorners = "pinRoundedCorners"
    static let pinShadow = "pinShadow"
    static let pinBorder = "pinBorder"
    static let urlSchemeEnabled = "urlSchemeEnabled"
    // Hotkeys (stored as "keyCode:modifiers" strings, modifiers = Carbon mask)
    static func hotkey(_ action: String) -> String { "hotkey.\(action)" }
    // Annotate
    static let colorPalette = "colorPalette"              // [String] hex
    // Parity additions
    static let hideIconsInScreenshots = "hideIconsInScreenshots" // Bool: exclude Finder desktop icons from captures
    static let qaShowInfo = "qaShowInfo"                  // Bool: show size/dimensions on hover
    static let highlighterSmartSize = "highlighterSmartSize" // Bool
    static let uploadKind = "uploadKind"                  // "none" | "http" | "s3"
    static let uploadHTTPURL = "uploadHTTPURL"
    static let uploadHTTPMethod = "uploadHTTPMethod"      // "PUT" | "POST"
    static let uploadHTTPField = "uploadHTTPField"        // multipart field for POST
    static let uploadHTTPResponseKey = "uploadHTTPResponseKey" // JSON key with the link (blank = response body / final URL)
    static let uploadS3Endpoint = "uploadS3Endpoint"      // e.g. https://s3.us-east-1.amazonaws.com
    static let uploadS3Region = "uploadS3Region"
    static let uploadS3Bucket = "uploadS3Bucket"
    static let uploadS3Prefix = "uploadS3Prefix"
    static let uploadS3AccessKey = "uploadS3AccessKey"    // access key id (secret lives in Keychain)
    static let uploadS3PublicBase = "uploadS3PublicBase"  // optional public URL base / custom domain
    static let uploadS3PathStyle = "uploadS3PathStyle"    // Bool
    static let uploadRandomNames = "uploadRandomNames"    // Bool
}

enum Prefs {
    static let d = UserDefaults.standard

    static func registerDefaults() {
        let pictures = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first!.path
        d.register(defaults: [
            PrefKey.saveDirectory: pictures,
            PrefKey.imageFormat: "png",
            PrefKey.jpegQuality: 0.9,
            PrefKey.fileNamePrefix: "Lenscap",
            PrefKey.retinaDownscale: false,
            PrefKey.afterShowQuickAccess: true,
            PrefKey.afterCopy: false,
            PrefKey.afterSave: true,
            PrefKey.afterOpenEditor: false,
            PrefKey.afterPin: false,
            PrefKey.playSound: true,
            PrefKey.showCursor: false,
            PrefKey.freezeScreen: false,
            PrefKey.showMagnifier: true,
            PrefKey.showCrosshair: true,
            PrefKey.timerSeconds: 5,
            PrefKey.windowShadow: true,
            PrefKey.windowBackground: 0,
            PrefKey.windowBackgroundColor: "#6E5BFF",
            PrefKey.windowPadding: 48.0,
            PrefKey.qaPosition: "left",
            PrefKey.qaAutoClose: false,
            PrefKey.qaAutoCloseSeconds: 10.0,
            PrefKey.qaSize: 220.0,
            PrefKey.qaCloseAfterAction: true,
            PrefKey.recFPS: 60,
            PrefKey.recQuality: 2,
            PrefKey.recRetina: true,
            PrefKey.recMic: false,
            PrefKey.recSystemAudio: false,
            PrefKey.recShowCursor: true,
            PrefKey.recShowClicks: true,
            PrefKey.recClickColor: "#FF3B30",
            PrefKey.recClickSize: 36.0,
            PrefKey.recClickFilled: false,
            PrefKey.recShowKeystrokes: false,
            PrefKey.recKeystrokesCommandOnly: false,
            PrefKey.recKeystrokesDark: true,
            PrefKey.recKeystrokesPosition: "bottom",
            PrefKey.recCamera: false,
            PrefKey.recCameraShape: "circle",
            PrefKey.recCameraSize: 180.0,
            PrefKey.recHideDesktopIcons: false,
            PrefKey.recDoNotDisturb: false,
            PrefKey.recMenuBarTimer: true,
            PrefKey.recCountdown: 3,
            PrefKey.gifFPS: 15,
            PrefKey.gifMaxWidth: 960,
            PrefKey.recOpenEditorAfter: false,
            PrefKey.showMenuBarIcon: true,
            PrefKey.hideIconsWhileCapturing: false,
            PrefKey.shutterSound: "Screen Capture",
            PrefKey.afterUpload: false,
            PrefKey.afterRecShowQuickAccess: true,
            PrefKey.afterRecCopy: false,
            PrefKey.afterRecSave: true,
            PrefKey.afterRecUpload: false,
            PrefKey.qaMoveToActiveScreen: true,
            PrefKey.qaAutoCloseAction: "close",
            PrefKey.qaCloseAfterDragging: true,
            PrefKey.qaCloseAfterUploading: true,
            PrefKey.qaSaveBehavior: "exportLocation",
            PrefKey.wallpaperMode: "desktop",
            PrefKey.wallpaperBuiltin: 0,
            PrefKey.wallpaperImagePath: "",
            PrefKey.wallpaperColor: "#3D3BF3",
            PrefKey.wallpaperUpdateOnSpaces: true,
            PrefKey.convertToSRGB: false,
            PrefKey.addBorder: false,
            PrefKey.backgroundPreset: "",
            PrefKey.crosshairMode: "always",
            PrefKey.recShowControls: true,
            PrefKey.recRememberSelection: true,
            PrefKey.recDimScreen: false,
            PrefKey.recShowCountdown: true,
            PrefKey.recMaxResolution: "original",
            PrefKey.recAudioMono: false,
            PrefKey.recAudioSeparateTracks: false,
            PrefKey.recClickAnimation: true,
            PrefKey.recKeystrokesSize: 34.0,
            PrefKey.recCameraPosition: "bottomRight",
            PrefKey.recCameraDevice: "",
            PrefKey.recMicDevice: "",
            PrefKey.gifOptimize: true,
            PrefKey.gifQuality: 0.8,
            PrefKey.annoInverseArrow: false,
            PrefKey.annoSmoothDrawing: true,
            PrefKey.annoRememberBackground: false,
            PrefKey.annoShadowOnObjects: true,
            PrefKey.annoAutoExpandCanvas: false,
            PrefKey.annoAlwaysOnTop: false,
            PrefKey.annoShowDockIcon: true,
            PrefKey.annoShowColorNames: false,
            PrefKey.askForName: false,
            PrefKey.fileNameFormat: "Lenscap %y-%m-%d at %H.%M.%S",
            PrefKey.fileNameRemoveIllegal: true,
            PrefKey.fileNameUTC: false,
            PrefKey.fileNameCounter: 1,
            PrefKey.retinaSuffix: false,
            PrefKey.clipboardMode: "fileAndImage",
            PrefKey.ocrLanguage: "auto",
            PrefKey.ocrKeepLineBreaks: true,
            PrefKey.ocrDetectLinks: false,
            PrefKey.allInOneRememberSelection: true,
            PrefKey.pinRoundedCorners: true,
            PrefKey.pinShadow: true,
            PrefKey.pinBorder: false,
            PrefKey.urlSchemeEnabled: true,
            PrefKey.uploadS3Endpoint: "",
            PrefKey.uploadS3Region: "auto",
            PrefKey.uploadS3Bucket: "",
            PrefKey.uploadS3AccessKey: "",
            PrefKey.uploadS3PublicBase: "",
            PrefKey.uploadS3Prefix: "",
            PrefKey.historyDays: 30,
            PrefKey.hideDesktopIcons: false,
            PrefKey.hideIconsInScreenshots: false,
            PrefKey.qaShowInfo: true,
            PrefKey.highlighterSmartSize: true,
            PrefKey.uploadKind: "none",
            PrefKey.uploadHTTPMethod: "PUT",
            PrefKey.uploadHTTPField: "file",
            PrefKey.uploadS3PathStyle: true,
            PrefKey.uploadRandomNames: true,
            PrefKey.colorPalette: ["#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#007AFF", "#AF52DE", "#000000", "#FFFFFF"],
        ])
    }

    static func bool(_ k: String) -> Bool { d.bool(forKey: k) }
    static func int(_ k: String) -> Int { d.integer(forKey: k) }
    static func double(_ k: String) -> Double { d.double(forKey: k) }
    static func string(_ k: String) -> String { d.string(forKey: k) ?? "" }
    static func set(_ v: Any?, _ k: String) { d.set(v, forKey: k) }

    static var saveDirectory: URL {
        let p = (string(PrefKey.saveDirectory) as NSString).expandingTildeInPath
        return URL(fileURLWithPath: p, isDirectory: true)
    }
    static var imageExtension: String { let f = string(PrefKey.imageFormat); return ["jpg", "tiff"].contains(f) ? f : "png" }
    static var lastAreaRect: CGRect? {
        get { let s = string(PrefKey.lastAreaRect); return s.isEmpty ? nil : NSRectFromString(s) }
        set { set(newValue.map { NSStringFromRect($0) }, PrefKey.lastAreaRect) }
    }
}

extension NSColor {
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        if s.count == 8 {
            self.init(srgbRed: CGFloat((v >> 24) & 0xff) / 255, green: CGFloat((v >> 16) & 0xff) / 255,
                      blue: CGFloat((v >> 8) & 0xff) / 255, alpha: CGFloat(v & 0xff) / 255)
        } else {
            self.init(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                      blue: CGFloat(v & 0xff) / 255, alpha: 1)
        }
    }
    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        let r = Int(round(c.redComponent * 255)), g = Int(round(c.greenComponent * 255)), b = Int(round(c.blueComponent * 255))
        let a = Int(round(c.alphaComponent * 255))
        return a == 255 ? String(format: "#%02X%02X%02X", r, g, b) : String(format: "#%02X%02X%02X%02X", r, g, b, a)
    }
}
