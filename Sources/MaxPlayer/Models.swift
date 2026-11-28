import Foundation

struct Marker: Codable, Identifiable, Hashable {
    var id = UUID()
    var time: Double
    var name: String
}

/// What is known about one file (analysis results and the user's own marks). Kept between launches.
struct TrackMeta: Codable {
    var stamp: String = ""               // size + modification time the analysis belongs to
    var title: String?
    var artist: String?
    var album: String?
    var duration: Double?
    var sampleRate: Double?
    var channels: Int?
    var bits: Int?
    var codec: String?
    var hasVideo: Bool?
    var lufs: Double?
    var lra: Double?
    var truePeak: Double?
    var bpm: Double?
    var key: Int?
    var overview: [Int8]?                // 200 columns, min and max pairs, for the playlist thumbnails
    var clips: [Double]?                 // clipped stretches as start/end seconds pairs
    var markers: [Marker] = []
    var loopA: Double?
    var loopB: Double?
    var lastPosition: Double?
    var color: Int?
    var analyzed: Bool { lufs != nil && overview != nil }
}

struct Track: Codable, Identifiable, Hashable {
    var id = UUID()
    var path: String
    var url: URL { URL(fileURLWithPath: path) }
    var fileName: String { url.deletingPathExtension().lastPathComponent }
    var ext: String { url.pathExtension.uppercased() }
}

struct Playlist: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var tracks: [Track] = []
    var watchedFolder: String?
}

struct LibraryState: Codable {
    var playlists: [Playlist] = [Playlist(name: "Playlist")]
    var selected: UUID?
    var playingPlaylist: UUID?
    var playingTrack: UUID?
}

func fileStamp(_ path: String) -> String {
    guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return "" }
    let size = (a[.size] as? NSNumber)?.int64Value ?? 0
    let m = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    return "\(size)-\(Int(m))"
}

enum Storage {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("Max Player", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: d)
    }
    static func save<T: Encodable>(_ value: T, _ name: String) {
        guard let d = try? JSONEncoder().encode(value) else { return }
        try? d.write(to: folder.appendingPathComponent(name), options: .atomic)
    }
    /// where decoded audio lives while a file is open (the user can move it to another disk)
    static var cacheFolder: URL {
        let custom = UserDefaults.standard.string(forKey: K.cacheFolder) ?? ""
        var dir: URL
        if !custom.isEmpty, FileManager.default.isWritableFile(atPath: custom) {
            dir = URL(fileURLWithPath: custom).appendingPathComponent("Max Player Cache", isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
            dir = base.appendingPathComponent("Max Player", isDirectory: true)
        }
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        catch { dir = URL(fileURLWithPath: NSTemporaryDirectory()) }
        return dir
    }
    static func clearCache() {
        let dir = cacheFolder
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for f in items where f.pathExtension == "f32" || f.pathExtension == "mp4" || f.pathExtension == "tmp" { try? FileManager.default.removeItem(at: f) }
    }
}
