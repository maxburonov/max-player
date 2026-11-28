import Foundation
import AVFoundation
import MaxCore

/// Decoded audio of one file: 32-bit float, always two channels interleaved, at the file's own sample rate.
/// It lives in a memory-mapped cache file (already unlinked, so it disappears with the object) and fills up
/// while the file is still being decoded. The waveform peaks and the loudness measurement grow with it.
final class AudioData: @unchecked Sendable {
    let ptr: UnsafeMutablePointer<Float>
    let capacityFrames: Int
    let sampleRate: Double
    let sourceChannels: Int
    let peaks: OpaquePointer
    private let loud: OpaquePointer
    private let mapBytes: Int
    private let fd: Int32
    private let lock = NSLock()
    private var _frames = 0
    private var _finished = false
    private var _failed: String?

    var codec = ""
    var bits = 0
    var hasVideo = false
    var videoCodec: String?
    var videoPixFmt: String?
    var needsRemux = false
    var estimatedDuration: Double = 0

    var frames: Int { lock.lock(); defer { lock.unlock() }; return _frames }
    var finished: Bool { lock.lock(); defer { lock.unlock() }; return _finished }
    var failure: String? { lock.lock(); defer { lock.unlock() }; return _failed }
    var duration: Double {
        let f = finished ? frames : max(frames, Int(estimatedDuration * sampleRate))
        return Double(f) / sampleRate
    }

    /// `inMemory`: small buffers for background analysis live in anonymous memory instead of the cache folder.
    init?(capacityFrames: Int, sampleRate: Double, sourceChannels: Int, inMemory: Bool = false) {
        let cap = max(capacityFrames, 1024)
        let bytes = cap * 2 * MemoryLayout<Float>.size
        var f: Int32 = -1
        var raw: UnsafeMutableRawPointer?
        if inMemory && bytes < 700_000_000 {
            raw = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0)
        } else {
            let path = Storage.cacheFolder.appendingPathComponent(UUID().uuidString + ".f32").path
            f = open(path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
            guard f >= 0 else { return nil }
            guard ftruncate(f, off_t(bytes)) == 0 else { close(f); unlink(path); return nil }
            raw = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, f, 0)
            unlink(path)
        }
        guard let mapped = raw, mapped != MAP_FAILED else { if f >= 0 { close(f) }; return nil }
        self.ptr = mapped.bindMemory(to: Float.self, capacity: cap * 2)
        self.capacityFrames = cap
        self.mapBytes = bytes
        self.fd = f
        self.sampleRate = sampleRate
        self.sourceChannels = max(1, sourceChannels)
        self.peaks = mc_peaks_create(2)
        self.loud = mc_loud_create(Int32(min(2, max(1, sourceChannels))), sampleRate)
    }

    deinit {
        munmap(ptr, mapBytes)
        if fd >= 0 { close(fd) }
        mc_peaks_free(peaks)
        mc_loud_free(loud)
    }

    /// room left, in frames
    var space: Int { capacityFrames - frames }
    /// where the decoder writes next
    var writePointer: UnsafeMutablePointer<Float> { ptr + frames * 2 }

    /// `n` new stereo frames have been written at `writePointer`
    func commit(_ n: Int) {
        guard n > 0 else { return }
        let start = frames
        let count = min(n, capacityFrames - start)
        guard count > 0 else { return }
        mc_peaks_append(peaks, ptr + start * 2, Int64(count))
        mc_loud_feed(loud, ptr + start * 2, Int64(count), 2)
        lock.lock(); _frames = start + count; lock.unlock()
    }
    func finish(error: String? = nil) {
        lock.lock(); _finished = true; _failed = error; lock.unlock()
    }

    /// loudness of everything decoded so far
    func loudness() -> mc_loudness { mc_loud_finish(loud) }
    func clipRegions() -> [Double] {
        var s = [Int64](repeating: 0, count: 500), e = [Int64](repeating: 0, count: 500)
        let n = Int(mc_loud_clip_regions(loud, &s, &e, 500))
        var out: [Double] = []
        for i in 0..<n { out.append(Double(s[i]) / sampleRate); out.append(Double(e[i]) / sampleRate) }
        return out
    }
    /// 200 columns of min/max for the playlist thumbnail
    func overview() -> [Int8] {
        let n = 200
        var mn = [Float](repeating: 0, count: n), mx = [Float](repeating: 0, count: n)
        mc_peaks_query(peaks, nil, 0, Int64(max(1, frames)), Int32(n), -1, &mn, &mx)
        var out = [Int8](repeating: 0, count: n * 2)
        for i in 0..<n {
            out[i * 2] = Int8(max(-127, min(127, (mn[i] * 127).rounded())))
            out[i * 2 + 1] = Int8(max(-127, min(127, (mx[i] * 127).rounded())))
        }
        return out
    }
    /// nearest zero crossing of the left channel around `seconds` (within 5 ms); used to snap loop points
    func zeroCrossing(near seconds: Double) -> Double {
        let n = frames
        guard n > 2 else { return seconds }
        let c = max(1, min(n - 1, Int(seconds * sampleRate)))
        let reach = Int(sampleRate * 0.005)
        for d in 0...reach {
            for i in [c + d, c - d] where i >= 1 && i < n {
                let a = ptr[(i - 1) * 2], b = ptr[i * 2]
                if (a <= 0 && b > 0) || (a >= 0 && b < 0) { return Double(i) / sampleRate }
            }
        }
        return seconds
    }
}

enum DecodeError: LocalizedError {
    case noAudio, cannotOpen(String), needsFFmpeg, noSpace
    var errorDescription: String? {
        switch self {
        case .noAudio: return "This file has no audio track."
        case .cannotOpen(let s): return "Cannot open this file. \(s)"
        case .needsFFmpeg: return "macOS cannot read this format by itself. \(FFmpeg.installHint)"
        case .noSpace: return "Not enough space for the audio cache. Choose another cache folder in Settings > Waveform."
        }
    }
}

/// One running decode. `cancel()` stops it; the AudioData stays valid with what was decoded.
final class DecodeJob: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false
    private var process: Process?
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    func cancel() {
        lock.lock(); _cancelled = true; let p = process; lock.unlock()
        if let p, p.isRunning { p.terminate() }
    }
    fileprivate func attach(_ p: Process) { lock.lock(); process = p; lock.unlock() }
}

enum Decoder {
    /// Opens a file and starts decoding it on a background thread. Returns as soon as the format is known.
    /// `inMemory` is for background analysis: the audio is not kept in the cache folder.
    static func open(_ url: URL, inMemory: Bool = false) async throws -> (AudioData, DecodeJob) {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw DecodeError.cannotOpen("The file is missing or cannot be read.") }
        let job = DecodeJob()
        if let r = try await openNative(url, job: job, inMemory: inMemory) { return (r, job) }
        return (try openFFmpeg(url, job: job, inMemory: inMemory), job)
    }

    /// The cache is written through a memory mapping: a full disk would crash the app, so check before starting.
    private static func checkSpace(seconds: Double, rate: Double, inMemory: Bool) throws {
        guard seconds > 0 else { return }
        let need = Int64(seconds * rate) * 8
        if inMemory && need < 700_000_000 { return }
        // some volumes (external disks) report 0 for the "important usage" figure: fall back to the plain one, and
        // when nothing is known do not refuse
        let values = try? Storage.cacheFolder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        var free: Int64 = values?.volumeAvailableCapacityForImportantUsage ?? 0
        if free <= 0 { free = Int64(values?.volumeAvailableCapacity ?? 0) }
        if free > 0, free < need + 300_000_000 { throw DecodeError.noSpace }
    }

    // MARK: AVFoundation (WAV, AIFF, CAF, FLAC, MP3, AAC, ALAC, MP4, MOV ...)
    private static func openNative(_ url: URL, job: DecodeJob, inMemory: Bool) async throws -> AudioData? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        guard let track = audioTracks.first else {
            // a video without sound (screen recording, silent clip): play the picture, the waveform stays empty
            if MediaKind.nativeVideo.contains(url.pathExtension.lowercased()),
               let v = try? await asset.loadTracks(withMediaType: .video), !v.isEmpty {
                let s = ((try? await asset.load(.duration)) ?? .zero).seconds
                guard let d = AudioData(capacityFrames: 1024, sampleRate: 48000, sourceChannels: 2, inMemory: true) else { throw DecodeError.noSpace }
                d.estimatedDuration = s.isFinite ? max(0, s) : 0
                d.hasVideo = true
                d.finish()
                return d
            }
            // not readable here, or no audio: let ffmpeg decide
            return nil
        }
        guard let descs = try? await track.load(.formatDescriptions), let desc = descs.first,
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else { return nil }
        let asbd = asbdPtr.pointee
        let rate = asbd.mSampleRate
        guard rate >= 4000 else { return nil }
        let seconds = ((try? await asset.load(.duration)) ?? .zero).seconds
        let duration = seconds.isFinite && seconds > 0 ? seconds : 0
        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []

        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVNumberOfChannelsKey: 2,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        // room for a duration that was reported a little short (the mapping is sparse: unused room costs nothing)
        let room = duration > 0 ? duration * 1.01 + 30.0 : 6 * 3600.0
        try checkSpace(seconds: duration, rate: rate, inMemory: inMemory)
        let capacity = Int(room * rate) + 65536
        guard let data = AudioData(capacityFrames: capacity, sampleRate: rate, sourceChannels: Int(asbd.mChannelsPerFrame), inMemory: inMemory && duration > 0) else { throw DecodeError.noSpace }
        data.estimatedDuration = duration
        data.codec = codecName(asbd.mFormatID)
        data.bits = bitDepth(asbd)
        data.hasVideo = !videoTracks.isEmpty && MediaKind.isVideo(url)
        data.needsRemux = false

        let thread = Thread {
            while !job.cancelled, reader.status == .reading, let sb = output.copyNextSampleBuffer() {
                guard let bb = CMSampleBufferGetDataBuffer(sb) else { continue }
                let len = CMBlockBufferGetDataLength(bb)
                let n = min(len / (2 * MemoryLayout<Float>.size), data.space)
                if n <= 0 { break }
                if CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: n * 2 * MemoryLayout<Float>.size, destination: data.writePointer) == kCMBlockBufferNoErr {
                    data.commit(n)
                }
            }
            if job.cancelled { reader.cancelReading() }
            let failed = reader.status == .failed && data.frames == 0
            data.finish(error: failed ? (reader.error?.localizedDescription ?? "Decoding failed.") : nil)
        }
        thread.name = "MaxPlayer.decode"
        thread.qualityOfService = .userInitiated
        thread.start()
        return data
    }

    private static func codecName(_ id: AudioFormatID) -> String {
        switch id {
        case kAudioFormatLinearPCM: return "PCM"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD: return "AAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatOpus: return "OPUS"
        case kAudioFormatAC3: return "AC3"
        case kAudioFormatEnhancedAC3: return "E-AC3"
        default: return ""
        }
    }
    private static func bitDepth(_ a: AudioStreamBasicDescription) -> Int {
        if a.mFormatID == kAudioFormatLinearPCM { return Int(a.mBitsPerChannel) }
        if a.mFormatID == kAudioFormatAppleLossless || a.mFormatID == kAudioFormatFLAC {
            switch a.mFormatFlags { case 1: return 16; case 2: return 20; case 3: return 24; case 4: return 32; default: return 0 }
        }
        return 0
    }

    // MARK: ffmpeg (OGG, Opus, WMA, APE, MKV, WebM, AVI ...)
    private static func openFFmpeg(_ url: URL, job: DecodeJob, inMemory: Bool) throws -> AudioData {
        guard let tool = FFmpeg.ffmpeg else { throw DecodeError.needsFFmpeg }
        guard let info = FFmpeg.probe(url) else { throw DecodeError.cannotOpen("ffprobe could not read it.") }
        if !info.hasAudio, info.videoCodec != nil, MediaKind.isVideo(url) {
            // a video without sound: play the picture, the waveform stays empty
            guard let d = AudioData(capacityFrames: 1024, sampleRate: 48000, sourceChannels: 2, inMemory: true) else { throw DecodeError.noSpace }
            d.estimatedDuration = info.duration
            d.videoCodec = info.videoCodec
            d.videoPixFmt = info.videoPixFmt
            d.hasVideo = true
            d.needsRemux = true
            d.finish()
            return d
        }
        guard info.hasAudio, info.sampleRate >= 4000 else { throw DecodeError.noAudio }
        let rate = info.sampleRate
        // some containers report no duration (or one that is too short): leave generous room, the mapping is sparse
        let seconds = info.duration > 0 ? info.duration * 1.02 + 30.0 : 6 * 3600.0
        try checkSpace(seconds: info.duration, rate: rate, inMemory: inMemory)
        let capacity = Int(seconds * rate) + 65536
        guard let data = AudioData(capacityFrames: capacity, sampleRate: rate, sourceChannels: info.channels, inMemory: inMemory && info.duration > 0) else { throw DecodeError.noSpace }
        data.estimatedDuration = info.duration
        data.codec = info.audioCodec
        data.bits = info.bits
        data.videoCodec = info.videoCodec
        data.videoPixFmt = info.videoPixFmt
        data.hasVideo = info.videoCodec != nil && MediaKind.isVideo(url)
        data.needsRemux = data.hasVideo

        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        // mono goes to both channels at full level ("-ac 2" would lower it by 3 dB)
        let stereo = info.channels == 1 ? ["-af", "pan=stereo|c0=c0|c1=c0"] : ["-ac", "2"]
        p.arguments = ["-v", "error", "-nostdin", "-i", url.path, "-vn", "-map", "0:a:0"] + stereo + ["-f", "f32le", "-c:a", "pcm_f32le", "-"]
        let outPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { throw DecodeError.cannotOpen(error.localizedDescription) }
        job.attach(p)

        let thread = Thread {
            let h = outPipe.fileHandleForReading
            let frameBytes = 2 * MemoryLayout<Float>.size
            var carry = Data()
            while !job.cancelled {
                let chunk = h.availableData
                if chunk.isEmpty { break }
                carry.append(chunk)
                let n = min(carry.count / frameBytes, data.space)
                if n <= 0 { if data.space <= 0 { break } else { continue } }
                carry.withUnsafeBytes { raw in
                    if let base = raw.baseAddress { memcpy(data.writePointer, base, n * frameBytes) }
                }
                data.commit(n)
                carry.removeSubrange(0..<(n * frameBytes))
            }
            if p.isRunning { p.terminate() }
            p.waitUntilExit()
            data.finish(error: data.frames == 0 ? "ffmpeg could not decode this file." : nil)
        }
        thread.name = "MaxPlayer.decode.ffmpeg"
        thread.qualityOfService = .userInitiated
        thread.start()
        return data
    }
}

/// Tags and cover of a file (macOS first, ffprobe for the rest).
enum Tags {
    struct Info { var title: String?; var artist: String?; var album: String?; var duration: Double? }

    static func read(_ url: URL) async -> Info {
        var info = Info()
        let asset = AVURLAsset(url: url)
        if let items = try? await asset.load(.commonMetadata), !items.isEmpty {
            for item in items {
                guard let key = item.commonKey else { continue }
                if key == .commonKeyTitle { info.title = try? await item.load(.stringValue) }
                else if key == .commonKeyArtist { info.artist = try? await item.load(.stringValue) }
                else if key == .commonKeyAlbumName { info.album = try? await item.load(.stringValue) }
            }
        }
        if let d = try? await asset.load(.duration), d.seconds.isFinite, d.seconds > 0 { info.duration = d.seconds }
        if info.duration == nil, let p = FFmpeg.probe(url) {
            info.duration = p.duration > 0 ? p.duration : nil
            info.title = info.title ?? p.title; info.artist = info.artist ?? p.artist; info.album = info.album ?? p.album
        }
        return info
    }

    static func artwork(_ url: URL) async -> Data? {
        let asset = AVURLAsset(url: url)
        if let items = try? await asset.load(.commonMetadata) {
            for item in items where item.commonKey == .commonKeyArtwork {
                if let d = try? await item.load(.dataValue) { return d }
            }
        }
        // cover picture beside the file
        let dir = url.deletingLastPathComponent()
        for name in ["cover.jpg", "cover.png", "folder.jpg", "Cover.jpg", "artwork.jpg"] {
            if let d = try? Data(contentsOf: dir.appendingPathComponent(name)) { return d }
        }
        return nil
    }
}
