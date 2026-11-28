import AppKit
import SwiftUI
import Libmpv

/// The layer mpv draws into (through MoltenVK).
final class MpvMetalLayer: CAMetalLayer {
    // MoltenVK sets the drawable size to 1x1 to force a presentation to finish; that makes the picture flicker
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if Int(newValue.width) > 1 && Int(newValue.height) > 1 { super.drawableSize = newValue } }
    }
    // must change on the main thread to switch the screen into EDR mode
    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread { super.wantsExtendedDynamicRangeContent = newValue }
            else { DispatchQueue.main.sync { super.wantsExtendedDynamicRangeContent = newValue } }
        }
    }
}

struct MpvTrack: Identifiable, Hashable {
    let id: Int
    let name: String
}

/// libmpv inside the app: plays MKV, WebM, AVI and everything else ffmpeg reads, directly, without converting first.
final class MpvEngine {
    let layer = MpvMetalLayer()
    private var mpv: OpaquePointer?
    private let queue = DispatchQueue(label: "maxplayer.mpv", qos: .userInitiated)
    private enum Phase { case idle, starting, opening, loaded }
    private var phase: Phase = .idle
    private var pendingStart: Double = 0
    private var endReported = false
    var onLoaded: (() -> Void)?
    var onFailed: (() -> Void)?

    var isLoaded: Bool { phase == .loaded }

    private func ensure() -> Bool {
        if mpv != nil { return true }
        guard let h = mpv_create() else { return false }
        layer.framebufferOnly = true
        layer.backgroundColor = NSColor.black.cgColor
        var wid = layer
        mpv_set_option(h, "wid", MPV_FORMAT_INT64, &wid)
        mpv_request_log_messages(h, "no")
        let options: [(String, String)] = [
            ("vo", "gpu-next"), ("gpu-api", "vulkan"), ("gpu-context", "moltenvk"), ("hwdec", "videotoolbox"),
            ("ytdl", "no"), ("osc", "no"), ("input-default-bindings", "no"), ("input-vo-keyboard", "no"),
            ("input-media-keys", "no"), ("keep-open", "yes"), ("idle", "yes"), ("force-window", "no"),
            ("audio-display", "no"), ("subs-fallback", "yes"), ("sub-auto", "fuzzy"), ("osd-level", "0"),
            ("save-position-on-quit", "no"), ("config", "no"), ("terminal", "no"),
        ]
        for (k, v) in options { mpv_set_option_string(h, k, v) }
        guard mpv_initialize(h) >= 0 else { mpv_terminate_destroy(h); return false }
        mpv = h
        mpv_set_wakeup_callback(h, { ctx in
            guard let ctx else { return }
            Unmanaged<MpvEngine>.fromOpaque(ctx).takeUnretainedValue().readEvents()
        }, Unmanaged.passUnretained(self).toOpaque())
        return true
    }

    private func readEvents() {
        queue.async { [weak self] in
            guard let self, let h = self.mpv else { return }
            while true {
                guard let event = mpv_wait_event(h, 0) else { break }
                let id = event.pointee.event_id
                if id == MPV_EVENT_NONE { break }
                if id == MPV_EVENT_START_FILE {
                    DispatchQueue.main.async { if self.phase == .starting { self.phase = .opening } }
                } else if id == MPV_EVENT_FILE_LOADED {
                    DispatchQueue.main.async {
                        guard self.phase == .opening || self.phase == .starting else { return }
                        self.phase = .loaded
                        if self.pendingStart > 0 { self.seek(self.pendingStart) }
                        self.onLoaded?()
                    }
                } else if id == MPV_EVENT_END_FILE {
                    // with keep-open the end of a file does not come here; an end while still opening means it could not be opened
                    DispatchQueue.main.async {
                        if self.phase == .opening { self.phase = .idle; self.onFailed?() }
                    }
                }
            }
        }
    }

    // MARK: commands and properties

    @discardableResult
    private func command(_ name: String, _ args: [String] = []) -> Int32 {
        guard let h = mpv else { return -1 }
        var cargs: [UnsafePointer<CChar>?] = ([name] + args).map { UnsafePointer<CChar>(strdup($0)) }
        cargs.append(nil)
        defer { for p in cargs { if let p { free(UnsafeMutablePointer(mutating: p)) } } }
        return mpv_command(h, &cargs)
    }
    private func setString(_ name: String, _ value: String) { if let h = mpv { mpv_set_property_string(h, name, value) } }
    private func setDouble(_ name: String, _ value: Double) {
        guard let h = mpv else { return }
        var v = value
        mpv_set_property(h, name, MPV_FORMAT_DOUBLE, &v)
    }
    private func getDouble(_ name: String) -> Double {
        guard let h = mpv else { return 0 }
        var v = Double(0)
        mpv_get_property(h, name, MPV_FORMAT_DOUBLE, &v)
        return v.isFinite ? v : 0
    }
    private func getInt(_ name: String) -> Int {
        guard let h = mpv else { return 0 }
        var v = Int64(0)
        mpv_get_property(h, name, MPV_FORMAT_INT64, &v)
        return Int(v)
    }
    private func getFlag(_ name: String) -> Bool {
        guard let h = mpv else { return false }
        var v = Int32(0)
        mpv_get_property(h, name, MPV_FORMAT_FLAG, &v)
        return v != 0
    }
    private func getString(_ name: String) -> String? {
        guard let h = mpv, let c = mpv_get_property_string(h, name) else { return nil }
        defer { mpv_free(c) }
        return String(cString: c)
    }

    // MARK: playback

    /// Starts loading; `onLoaded` (or `onFailed`) is called on the main thread.
    func load(_ url: URL, start: Double, paused: Bool) -> Bool {
        guard ensure() else { return false }
        phase = .starting
        pendingStart = start
        endReported = false
        setString("pause", paused ? "yes" : "no")
        return command("loadfile", [url.path, "replace"]) >= 0
    }
    func unload() {
        guard mpv != nil, phase != .idle else { return }
        phase = .idle
        command("stop")
    }
    var position: Double { phase == .loaded ? max(0, getDouble("time-pos")) : 0 }
    var duration: Double { phase == .loaded ? max(0, getDouble("duration")) : 0 }
    func play(rate: Double) {
        if getFlag("eof-reached") { seek(0) }
        setDouble("speed", max(0.25, min(4.0, rate)))
        setString("pause", "no")
    }
    func pause() { setString("pause", "yes") }
    func seek(_ seconds: Double) {
        endReported = false
        command("seek", [String(format: "%.3f", max(0, seconds)), "absolute+exact"])
    }
    func step(_ frames: Int) { command(frames >= 0 ? "frame-step" : "frame-back-step") }
    func setKeepPitch(_ on: Bool) { setString("audio-pitch-correction", on ? "yes" : "no") }
    /// linear gain 0...1 (mpv's own volume curve is cubic)
    func setGain(_ gain: Double) { setDouble("volume", 100.0 * pow(max(0, min(1, gain)), 1.0 / 3.0)) }

    /// true once, when the file has played to its end
    func takeEnded() -> Bool {
        guard phase == .loaded, !endReported, getFlag("eof-reached") else { return false }
        endReported = true
        return true
    }

    func tracks(_ type: String) -> [MpvTrack] {
        guard phase == .loaded else { return [] }
        var out: [MpvTrack] = []
        let n = getInt("track-list/count")
        for i in 0..<max(0, n) where getString("track-list/\(i)/type") == type {
            let id = getInt("track-list/\(i)/id")
            let title = getString("track-list/\(i)/title") ?? ""
            let lang = getString("track-list/\(i)/lang") ?? ""
            var name = [title, lang.isEmpty ? "" : "(\(lang))"].filter { !$0.isEmpty }.joined(separator: " ")
            if name.isEmpty { name = "Track \(id)" }
            out.append(MpvTrack(id: id, name: name))
        }
        return out
    }
    func selectAudio(_ id: Int) { setString("aid", String(id)) }
    func selectSubtitle(_ id: Int?) { setString("sid", id.map(String.init) ?? "no") }

    func snapshot(to url: URL) -> Bool {
        guard phase == .loaded else { return false }
        return command("screenshot-to-file", [url.path, "video"]) >= 0
    }
}

/// Hosts the mpv layer.
final class MpvLayerView: NSView {
    private let metal: MpvMetalLayer
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    init(layer metal: MpvMetalLayer) {
        self.metal = metal
        super.init(frame: .zero)
        layer = metal
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func fit() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metal.frame = bounds
        metal.contentsScale = scale
        metal.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        CATransaction.commit()
    }
    override func layout() { super.layout(); fit() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); fit() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); fit() }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() } else { onClick?() }
    }
}

struct MpvSurface: NSViewRepresentable {
    let engine: MpvEngine
    var onClick: () -> Void
    var onDoubleClick: () -> Void
    func makeNSView(context: Context) -> MpvLayerView {
        let v = MpvLayerView(layer: engine.layer)
        v.onClick = onClick
        v.onDoubleClick = onDoubleClick
        return v
    }
    func updateNSView(_ v: MpvLayerView, context: Context) {
        v.onClick = onClick
        v.onDoubleClick = onDoubleClick
    }
}
