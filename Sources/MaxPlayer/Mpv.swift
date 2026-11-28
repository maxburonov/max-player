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
///
/// Threading: the main thread never makes a blocking call into mpv. While mpv opens its video output it needs the
/// main thread (the Metal layer is configured there), so a main thread waiting inside mpv would be a deadlock.
/// Commands and property changes go through a serial background queue; time, duration and end-of-file come from
/// property observers and are read from a cache.
final class MpvEngine {
    let layer = MpvMetalLayer()
    private var mpv: OpaquePointer?
    private let events = DispatchQueue(label: "maxplayer.mpv.events", qos: .userInitiated)
    private let work = DispatchQueue(label: "maxplayer.mpv.commands", qos: .userInitiated)
    private enum Phase { case idle, starting, opening, loaded }
    private var phase: Phase = .idle                 // main thread only
    private var pendingStart: Double = 0
    private var endReported = false
    private let lock = NSLock()
    private var cachedPosition: Double = 0
    private var cachedDuration: Double = 0
    private var cachedEOF = false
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
        mpv_observe_property(h, 1, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(h, 2, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(h, 3, "eof-reached", MPV_FORMAT_FLAG)
        mpv_set_wakeup_callback(h, { ctx in
            guard let ctx else { return }
            Unmanaged<MpvEngine>.fromOpaque(ctx).takeUnretainedValue().readEvents()
        }, Unmanaged.passUnretained(self).toOpaque())
        return true
    }

    private func readEvents() {
        events.async { [weak self] in
            guard let self, let h = self.mpv else { return }
            while true {
                guard let event = mpv_wait_event(h, 0) else { break }
                let id = event.pointee.event_id
                if id == MPV_EVENT_NONE { break }
                if id == MPV_EVENT_PROPERTY_CHANGE {
                    guard let prop = UnsafePointer<mpv_event_property>(OpaquePointer(event.pointee.data))?.pointee,
                          let namePtr = prop.name else { continue }
                    let name = String(cString: namePtr)
                    if prop.format == MPV_FORMAT_DOUBLE, let v = UnsafePointer<Double>(OpaquePointer(prop.data))?.pointee {
                        self.lock.lock()
                        if name == "time-pos" { self.cachedPosition = v.isFinite ? max(0, v) : 0 }
                        else if name == "duration" { self.cachedDuration = v.isFinite ? max(0, v) : 0 }
                        self.lock.unlock()
                    } else if prop.format == MPV_FORMAT_FLAG, let v = UnsafePointer<Int32>(OpaquePointer(prop.data))?.pointee {
                        self.lock.lock()
                        if name == "eof-reached" { self.cachedEOF = v != 0 }
                        self.lock.unlock()
                    }
                } else if id == MPV_EVENT_START_FILE {
                    DispatchQueue.main.async { if self.phase == .starting { self.phase = .opening } }
                } else if id == MPV_EVENT_FILE_LOADED {
                    DispatchQueue.main.async {
                        guard self.phase == .opening || self.phase == .starting else { return }
                        self.phase = .loaded
                        self.surfaceResized()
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

    // MARK: blocking calls (only ever on the `work` queue)

    @discardableResult
    private func commandNow(_ h: OpaquePointer, _ name: String, _ args: [String]) -> Int32 {
        var cargs: [UnsafePointer<CChar>?] = ([name] + args).map { UnsafePointer<CChar>(strdup($0)) }
        cargs.append(nil)
        defer { for p in cargs { if let p { free(UnsafeMutablePointer(mutating: p)) } } }
        return mpv_command(h, &cargs)
    }
    private func stringNow(_ h: OpaquePointer, _ name: String) -> String? {
        guard let c = mpv_get_property_string(h, name) else { return nil }
        defer { mpv_free(c) }
        return String(cString: c)
    }

    // MARK: non-blocking wrappers (safe on the main thread)

    private func command(_ name: String, _ args: [String] = [], done: ((Bool) -> Void)? = nil) {
        guard let h = mpv else { done?(false); return }
        work.async { [weak self] in
            let ok = (self?.commandNow(h, name, args) ?? -1) >= 0
            if let done { DispatchQueue.main.async { done(ok) } }
        }
    }
    private func setString(_ name: String, _ value: String) {
        guard let h = mpv else { return }
        work.async { mpv_set_property_string(h, name, value) }
    }
    private func setDouble(_ name: String, _ value: Double) {
        guard let h = mpv else { return }
        work.async { var v = value; mpv_set_property(h, name, MPV_FORMAT_DOUBLE, &v) }
    }

    // MARK: playback

    /// Starts loading; `onLoaded` (or `onFailed`) is called on the main thread.
    func load(_ url: URL, start: Double, paused: Bool) -> Bool {
        guard ensure() else { return false }
        phase = .starting
        pendingStart = start
        endReported = false
        lock.lock(); cachedPosition = 0; cachedDuration = 0; cachedEOF = false; lock.unlock()
        setString("pause", paused ? "yes" : "no")
        command("loadfile", [url.path, "replace"]) { [weak self] ok in
            guard let self, !ok, self.phase == .starting || self.phase == .opening else { return }
            self.phase = .idle
            self.onFailed?()
        }
        return true
    }
    /// The Metal layer changed size. mpv builds its swapchain once and did not follow a window that was still growing
    /// (the picture stayed small in a corner), so a moment after the size has settled the video output is rebuilt
    /// by switching the video track off and on again; the position is kept.
    private var kickWork: DispatchWorkItem?
    func surfaceResized() {
        kickWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .loaded, let h = self.mpv else { return }
            self.work.async {
                mpv_set_property_string(h, "vid", "no")
                mpv_set_property_string(h, "vid", "auto")
            }
        }
        kickWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: item)
    }

    func unload() {
        kickWork?.cancel()
        guard mpv != nil, phase != .idle else { return }
        phase = .idle
        command("stop")
    }
    var position: Double {
        guard phase == .loaded else { return 0 }
        lock.lock(); defer { lock.unlock() }
        return cachedPosition
    }
    var duration: Double {
        guard phase == .loaded else { return 0 }
        lock.lock(); defer { lock.unlock() }
        return cachedDuration
    }
    private var atEnd: Bool { lock.lock(); defer { lock.unlock() }; return cachedEOF }

    func play(rate: Double) {
        if atEnd { seek(0) }
        setDouble("speed", max(0.25, min(4.0, rate)))
        setString("pause", "no")
    }
    func pause() { setString("pause", "yes") }
    func seek(_ seconds: Double) {
        endReported = false
        let t = max(0, seconds)
        lock.lock(); cachedPosition = t; cachedEOF = false; lock.unlock()
        command("seek", [String(format: "%.3f", t), "absolute+exact"])
    }
    func step(_ frames: Int) { command(frames >= 0 ? "frame-step" : "frame-back-step") }
    func setKeepPitch(_ on: Bool) { setString("audio-pitch-correction", on ? "yes" : "no") }
    /// linear gain 0...1 (mpv's own volume curve is cubic)
    func setGain(_ gain: Double) { setDouble("volume", 100.0 * pow(max(0, min(1, gain)), 1.0 / 3.0)) }

    /// true once, when the file has played to its end
    func takeEnded() -> Bool {
        guard phase == .loaded, !endReported, atEnd else { return false }
        endReported = true
        return true
    }

    /// Audio ("audio") or subtitle ("sub") tracks; the answer arrives on the main thread.
    func tracks(_ type: String, done: @escaping ([MpvTrack]) -> Void) {
        guard phase == .loaded, let h = mpv else { done([]); return }
        work.async { [weak self] in
            var out: [MpvTrack] = []
            if let self {
                let n = Int(self.stringNow(h, "track-list/count") ?? "0") ?? 0
                for i in 0..<max(0, n) where self.stringNow(h, "track-list/\(i)/type") == type {
                    let id = Int(self.stringNow(h, "track-list/\(i)/id") ?? "") ?? (i + 1)
                    let title = self.stringNow(h, "track-list/\(i)/title") ?? ""
                    let lang = self.stringNow(h, "track-list/\(i)/lang") ?? ""
                    var name = [title, lang.isEmpty ? "" : "(\(lang))"].filter { !$0.isEmpty }.joined(separator: " ")
                    if name.isEmpty { name = "Track \(id)" }
                    out.append(MpvTrack(id: id, name: name))
                }
            }
            DispatchQueue.main.async { done(out) }
        }
    }
    func selectAudio(_ id: Int) { setString("aid", String(id)) }
    func selectSubtitle(_ id: Int?) { setString("sid", id.map(String.init) ?? "no") }

    func snapshot(to url: URL, done: @escaping (Bool) -> Void) {
        guard phase == .loaded else { done(false); return }
        command("screenshot-to-file", [url.path, "video"], done: done)
    }
}

/// Hosts the mpv layer.
final class MpvLayerView: NSView {
    private let metal: MpvMetalLayer
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onResized: (() -> Void)?
    private var lastSize = CGSize.zero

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
        if abs(bounds.width - lastSize.width) > 1.5 || abs(bounds.height - lastSize.height) > 1.5 {
            lastSize = bounds.size
            onResized?()
        }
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
        v.onResized = { [weak engine] in engine?.surfaceResized() }
        return v
    }
    func updateNSView(_ v: MpvLayerView, context: Context) {
        v.onClick = onClick
        v.onDoubleClick = onDoubleClick
        v.onResized = { [weak engine] in engine?.surfaceResized() }
    }
}
