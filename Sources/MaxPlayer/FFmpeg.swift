import Foundation

/// ffmpeg / ffprobe on this Mac: used for the formats macOS cannot read itself, for converting and for writing tags.
enum FFmpeg {
    static func find(_ tool: String) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        let custom = UserDefaults.standard.string(forKey: K.ffmpegPath) ?? ""
        if !custom.isEmpty {
            let u = URL(fileURLWithPath: custom)
            candidates.append(u.lastPathComponent == "ffmpeg" ? u.deletingLastPathComponent().appendingPathComponent(tool).path : u.appendingPathComponent(tool).path)
        }
        if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent(tool).path) }
        candidates += ["/opt/homebrew/bin/\(tool)", "/usr/local/bin/\(tool)", "/opt/local/bin/\(tool)", "/usr/bin/\(tool)"]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }
    static var ffmpeg: String? { find("ffmpeg") }
    static var ffprobe: String? { find("ffprobe") }
    static var available: Bool { ffmpeg != nil }
    static let installHint = "ffmpeg is missing from the app. Build the app again with “Build Max Player.command” (it downloads ffmpeg and puts it inside the app)."

    struct Result { var status: Int32; var out: Data; var err: String }
    private final class ErrBox: @unchecked Sendable { let lock = NSLock(); var data = Data() }

    /// Runs a tool and waits (call it off the main thread).
    static func run(_ path: String, _ args: [String], onErrLine: ((String) -> Void)? = nil, register: ((Process) -> Void)? = nil) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice
        let box = ErrBox()
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            box.lock.lock(); box.data.append(d); box.lock.unlock()
            if let cb = onErrLine, let s = String(data: d, encoding: .utf8) {
                for line in s.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) { cb(String(line)) }
            }
        }
        do { try p.run() } catch { return Result(status: -1, out: Data(), err: error.localizedDescription) }
        register?(p)
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        errPipe.fileHandleForReading.readabilityHandler = nil
        box.lock.lock(); let e = String(data: box.data, encoding: .utf8) ?? ""; box.lock.unlock()
        return Result(status: p.terminationStatus, out: out, err: e)
    }

    struct Probe {
        var duration: Double = 0
        var sampleRate: Double = 0
        var channels: Int = 0
        var audioCodec: String = ""
        var bits: Int = 0
        var videoCodec: String?
        var videoPixFmt: String?
        var hasAudio = false
        var title: String?
        var artist: String?
        var album: String?
    }

    static func probe(_ url: URL) -> Probe? {
        guard let tool = ffprobe else { return nil }
        let r = run(tool, ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path])
        guard r.status == 0, let obj = try? JSONSerialization.jsonObject(with: r.out) as? [String: Any] else { return nil }
        var p = Probe()
        let streams = obj["streams"] as? [[String: Any]] ?? []
        for s in streams {
            let type = s["codec_type"] as? String ?? ""
            if type == "audio", !p.hasAudio {
                p.hasAudio = true
                p.sampleRate = Double(s["sample_rate"] as? String ?? "") ?? 0
                p.channels = s["channels"] as? Int ?? 0
                p.audioCodec = (s["codec_name"] as? String ?? "").uppercased()
                p.bits = Int(s["bits_per_raw_sample"] as? String ?? "") ?? (s["bits_per_sample"] as? Int ?? 0)
                if let d = Double(s["duration"] as? String ?? ""), d > 0 { p.duration = d }
            } else if type == "video" {
                let disp = s["disposition"] as? [String: Any]
                let attached = (disp?["attached_pic"] as? Int ?? 0) != 0
                if !attached, p.videoCodec == nil { p.videoCodec = s["codec_name"] as? String; p.videoPixFmt = s["pix_fmt"] as? String }
            }
        }
        if let f = obj["format"] as? [String: Any] {
            if let d = Double(f["duration"] as? String ?? ""), d > 0, p.duration <= 0 { p.duration = d }
            if let tags = f["tags"] as? [String: Any] {
                func tag(_ k: String) -> String? {
                    for (key, v) in tags where key.lowercased() == k { return v as? String }
                    return nil
                }
                p.title = tag("title"); p.artist = tag("artist"); p.album = tag("album")
            }
        }
        // OGG and Opus keep their tags on the stream
        if p.title == nil, let st = streams.first(where: { ($0["codec_type"] as? String) == "audio" })?["tags"] as? [String: Any] {
            func streamTag(_ k: String) -> String? {
                for (key, v) in st where key.lowercased() == k { return v as? String }
                return nil
            }
            p.title = streamTag("title"); p.artist = p.artist ?? streamTag("artist"); p.album = p.album ?? streamTag("album")
        }
        return p
    }

    /// seconds from an ffmpeg "time=00:01:02.34" progress line
    static func progressSeconds(_ line: String) -> Double? {
        guard let r = line.range(of: "time=") else { return nil }
        let rest = line[r.upperBound...].prefix { !$0.isWhitespace }
        let parts = rest.split(separator: ":")
        guard parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
        return h * 3600 + m * 60 + s
    }
}

// MARK: - Converting

struct ConvertFormat: Identifiable, Hashable {
    let id: String
    let name: String
    let ext: String
    let args: [String]
    static let all: [ConvertFormat] = [
        .init(id: "wav16", name: "WAV 16-bit", ext: "wav", args: ["-c:a", "pcm_s16le"]),
        .init(id: "wav24", name: "WAV 24-bit", ext: "wav", args: ["-c:a", "pcm_s24le"]),
        .init(id: "wav32", name: "WAV 32-bit float", ext: "wav", args: ["-c:a", "pcm_f32le"]),
        .init(id: "aiff24", name: "AIFF 24-bit", ext: "aiff", args: ["-c:a", "pcm_s24be"]),
        .init(id: "flac", name: "FLAC", ext: "flac", args: ["-c:a", "flac", "-compression_level", "8"]),
        .init(id: "alac", name: "Apple Lossless (ALAC)", ext: "m4a", args: ["-c:a", "alac"]),
        .init(id: "mp3_320", name: "MP3 320 kbps", ext: "mp3", args: ["-c:a", "libmp3lame", "-b:a", "320k"]),
        .init(id: "mp3_v0", name: "MP3 VBR V0", ext: "mp3", args: ["-c:a", "libmp3lame", "-q:a", "0"]),
        .init(id: "mp3_192", name: "MP3 192 kbps", ext: "mp3", args: ["-c:a", "libmp3lame", "-b:a", "192k"]),
        .init(id: "aac_256", name: "AAC 256 kbps", ext: "m4a", args: ["-c:a", "aac", "-b:a", "256k"]),
        .init(id: "ogg", name: "OGG Vorbis (q6)", ext: "ogg", args: ["-c:a", "libvorbis", "-q:a", "6"]),
        .init(id: "opus", name: "Opus 160 kbps", ext: "opus", args: ["-c:a", "libopus", "-b:a", "160k"]),
    ]
}

enum FFmpegJobs {
    /// ffmpeg arguments that turn `input` into `output` in the given format (audio only, tags kept).
    static func convertArgs(input: String, output: String, format: ConvertFormat, sampleRate: Int) -> [String] {
        // global tags, and the stream tags too (OGG and Opus keep theirs on the stream)
        var a = ["-hide_banner", "-nostdin", "-y", "-i", input, "-vn", "-map", "0:a:0", "-map_metadata", "0", "-map_metadata", "0:s:a:0"]
        a += format.args
        // encoders do not take every rate: MP3 goes up to 48 kHz, Opus is always 48 kHz
        var rate = sampleRate
        if format.ext == "mp3", rate > 48000 { rate = 48000 }
        if format.ext == "opus" { rate = 0 }
        if rate > 0 { a += ["-ar", String(rate)] }
        if format.ext == "aiff" { a += ["-write_id3v2", "1"] }
        a.append(output)
        return a
    }

    /// ffmpeg arguments that rewrite tags without re-encoding. `cover` (a jpg/png) is attached when the container takes one.
    static func tagArgs(input: String, output: String, title: String, artist: String, album: String, cover: String?) -> [String] {
        let ext = (input as NSString).pathExtension.lowercased()
        let coverOK = cover != nil && ["mp3", "m4a", "flac"].contains(ext)
        var a = ["-hide_banner", "-nostdin", "-y", "-i", input]
        // audio plus an existing cover; never the data tracks (chapter tracks of an m4a cannot be copied this way)
        if coverOK, let c = cover { a += ["-i", c, "-map", "0:a", "-map", "1:v:0"] } else { a += ["-map", "0:a", "-map", "0:v?"] }
        a += ["-c", "copy", "-map_metadata", "0"]
        a += ["-metadata", "title=\(title)", "-metadata", "artist=\(artist)", "-metadata", "album=\(album)"]
        if ["ogg", "oga", "opus"].contains(ext) {
            // these keep their tags on the stream; the stream's own tags would win otherwise
            a += ["-metadata:s:a:0", "title=\(title)", "-metadata:s:a:0", "artist=\(artist)", "-metadata:s:a:0", "album=\(album)"]
        }
        if ext == "aiff" || ext == "aif" { a += ["-write_id3v2", "1"] }
        if coverOK {
            a += ["-disposition:v:0", "attached_pic"]
            if ext == "mp3" { a += ["-id3v2_version", "3", "-metadata:s:v", "title=Album cover", "-metadata:s:v", "comment=Cover (front)"] }
        }
        if ext == "mp3" && !coverOK { a += ["-id3v2_version", "3"] }
        a.append(output)
        return a
    }

    /// ffmpeg arguments that make a video AVPlayer can show (streams are copied when they already fit).
    static func remuxArgs(input: String, output: String, videoCodec: String, audioCodec: String, pixFmt: String = "") -> [String] {
        var a = ["-hide_banner", "-nostdin", "-y", "-i", input, "-map", "0:v:0", "-map", "0:a:0?", "-sn"]
        let v = videoCodec.lowercased()
        let pix = pixFmt.lowercased()
        // AVI carries no presentation times (B-frames come out in the wrong order when copied): re-encode those
        let avi = (input as NSString).pathExtension.lowercased() == "avi"
        let plain = pix.isEmpty || pix == "yuv420p" || pix == "yuvj420p"
        if v == "h264", plain, !avi { a += ["-c:v", "copy"] }
        else if v == "hevc", plain || pix == "yuv420p10le", !avi { a += ["-c:v", "copy", "-tag:v", "hvc1"] }
        else { a += ["-c:v", "h264_videotoolbox", "-b:v", "10M", "-pix_fmt", "yuv420p"] }
        let au = audioCodec.lowercased()
        if au == "aac" || au == "alac" || au == "ac3" { a += ["-c:a", "copy"] } else { a += ["-c:a", "aac", "-b:a", "256k"] }
        a += ["-movflags", "+faststart", output]
        return a
    }
}
