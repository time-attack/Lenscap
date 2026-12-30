import AppKit
import AVFoundation
import ImageIO

/// On-disk index record for one history entry.
struct HistoryIndexRecord: Codable {
    let id: UUID
    let kind: CaptureKind
    let date: Date
    /// Path relative to the History folder ("<uuid>/<original file name>").
    let filename: String
}

/// Keeps private copies of every capture for `Prefs.historyDays` days.
@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    @Published private(set) var items: [CapturedItem] = []
    private var thumbCache: [UUID: NSImage] = [:]
    let folder: URL
    private var indexURL: URL { folder.appendingPathComponent("index.json") }

    private init() {
        folder = Output.appSupport.appendingPathComponent("History", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        load()
        prune()
    }

    // MARK: public API

    func add(_ item: CapturedItem) {
        let days = Prefs.int(PrefKey.historyDays)
        guard days > 0 else { prune(); return }
        let src = item.url
        guard FileManager.default.fileExists(atPath: src.path) else { return }
        let dir = folder.appendingPathComponent(item.id.uuidString, isDirectory: true)
        let dest = dir.appendingPathComponent(src.lastPathComponent)
        let entry = CapturedItem(url: dest, kind: item.kind, savedToUserFolder: false, date: item.date, id: item.id)
        Task { @MainActor in
            let ok = await Task.detached(priority: .utility) { () -> Bool in
                let fm = FileManager.default
                try? fm.removeItem(at: dir)
                do {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    try fm.copyItem(at: src, to: dest)   // APFS clone when on the same volume
                    CursorTrack.move(from: src, to: dest, copy: true)
                    return true
                } catch { return false }
            }.value
            guard ok else { return }
            self.items.removeAll { $0.id == entry.id }
            self.thumbCache[entry.id] = nil
            self.items.insert(entry, at: 0)
            self.items.sort { $0.date > $1.date }
            self.prune()
            self.save()
        }
    }

    func remove(_ item: CapturedItem) {
        items.removeAll { $0.id == item.id }
        thumbCache[item.id] = nil
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(item.id.uuidString, isDirectory: true))
        save()
    }

    func clear() {
        for i in items { try? FileManager.default.removeItem(at: folder.appendingPathComponent(i.id.uuidString, isDirectory: true)) }
        items.removeAll()
        thumbCache.removeAll()
        save()
    }

    /// Drop entries older than the configured retention (0 days = keep nothing) or whose file vanished.
    func prune() {
        let days = Prefs.int(PrefKey.historyDays)
        let cutoff = Date().addingTimeInterval(-Double(max(0, days)) * 86_400)
        let fm = FileManager.default
        let expired = items.filter { days <= 0 || $0.date < cutoff || !fm.fileExists(atPath: $0.url.path) }
        guard !expired.isEmpty else { return }
        for i in expired {
            try? fm.removeItem(at: folder.appendingPathComponent(i.id.uuidString, isDirectory: true))
            thumbCache[i.id] = nil
        }
        let gone = Set(expired.map(\.id))
        items.removeAll { gone.contains($0.id) }
        save()
    }

    func thumbnail(for item: CapturedItem) async -> NSImage? {
        if let t = thumbCache[item.id] { return t }
        let url = item.url, video = item.kind == .video
        let cg: CGImage? = await Task.detached(priority: .utility) { () -> CGImage? in
            video ? await HistoryThumbs.video(url) : HistoryThumbs.image(url)
        }.value
        guard let cg else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbCache[item.id] = img
        return img
    }

    // MARK: persistence

    private func load() {
        guard let data = try? Data(contentsOf: indexURL) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let recs = try? dec.decode([HistoryIndexRecord].self, from: data) else { return }
        items = recs.map { CapturedItem(url: folder.appendingPathComponent($0.filename), kind: $0.kind, savedToUserFolder: false, date: $0.date, id: $0.id) }
            .sorted { $0.date > $1.date }
    }

    private func save() {
        let recs = items.map { HistoryIndexRecord(id: $0.id, kind: $0.kind, date: $0.date,
                                                  filename: "\($0.id.uuidString)/\($0.url.lastPathComponent)") }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        if let data = try? enc.encode(recs) { try? data.write(to: indexURL, options: .atomic) }
    }
}

enum HistoryThumbs {
    static let maxPixels = 520

    static func image(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    static func video(_ url: URL) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        if let r = try? await gen.image(at: CMTime(seconds: 0.2, preferredTimescale: 600)) { return r.image }
        return try? await gen.image(at: .zero).image
    }
}
