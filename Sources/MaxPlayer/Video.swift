import AppKit
import AVFoundation
import AVKit
import SwiftUI

struct VideoTrackChoice: Identifiable {
    let id: String
    let name: String
    let select: () -> Void
}

/// Picture playback. MP4 and MOV go through AVPlayer (Apple's own, with Picture in Picture); every other container
/// goes through the built-in mpv, which plays it directly. The sound of a video comes from the same engine.
final class VideoEngine: NSObject {
    let player = AVPlayer()
    let mpv = MpvEngine()
    private(set) var usingMpv = false
    let layer: AVPlayerLayer
    private(set) var pip: AVPictureInPictureController?
    private var endObserver: NSObjectProtocol?
    private var tempFile: URL?
    var onEnded: (() -> Void)?

    override init() {
        layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        super.init()
        player.actionAtItemEnd = .pause
        if AVPictureInPictureController.isPictureInPictureSupported() {
            pip = AVPictureInPictureController(playerLayer: layer)
        }
    }

    var hasItem: Bool { usingMpv ? mpv.isLoaded : player.currentItem != nil }
    var position: Double {
        if usingMpv { return mpv.position }
        let s = player.currentTime().seconds
        return s.isFinite ? max(0, s) : 0
    }
    var duration: Double {
        if usingMpv { return mpv.duration }
        guard let d = player.currentItem?.duration.seconds, d.isFinite else { return 0 }
        return d
    }

    /// Plays `url` with mpv. `ready(true)` when the file is open, `ready(false)` when it could not be opened.
    func loadMpv(_ url: URL, start: Double, autoplay: Bool, keepPitch: Bool, ready: @escaping (Bool) -> Void) {
        unload()
        usingMpv = true
        mpv.onLoaded = { ready(true) }
        mpv.onFailed = { ready(false) }
        mpv.setKeepPitch(keepPitch)
        if !mpv.load(url, start: start, paused: !autoplay) { ready(false) }
    }
    /// called from the player's tick: reports the end of an mpv file once
    func pollEnded() { if usingMpv, mpv.takeEnded() { onEnded?() } }
    /// linear gain 0...1
    func setVolume(_ gain: Float) {
        player.volume = gain
        mpv.setGain(Double(gain))
    }

    /// `temporary` is removed again when another file is loaded (a converted copy in the cache).
    func load(_ url: URL, temporary: Bool, keepPitch: Bool) {
        unload()
        usingMpv = false
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = keepPitch ? .timeDomain : .varispeed
        player.replaceCurrentItem(with: item)
        tempFile = temporary ? url : nil
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
            // only for the item that is still the current one (another file may have been started meanwhile)
            DispatchQueue.main.async { if let self, let item, self.player.currentItem === item { self.onEnded?() } }
        }
    }

    func unload() {
        mpv.onLoaded = nil
        mpv.onFailed = nil
        mpv.unload()
        usingMpv = false
        if let o = endObserver { NotificationCenter.default.removeObserver(o); endObserver = nil }
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let t = tempFile { try? FileManager.default.removeItem(at: t); tempFile = nil }
    }

    func play(rate: Double) {
        if usingMpv { mpv.play(rate: rate) } else { player.rate = Float(max(0.25, min(4.0, rate))) }
    }
    func pause() { if usingMpv { mpv.pause() } else { player.pause() } }
    func seek(_ seconds: Double) {
        if usingMpv { mpv.seek(seconds); return }
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func step(_ frames: Int) {
        if usingMpv { mpv.pause(); mpv.step(frames); return }
        player.pause()
        player.currentItem?.step(byCount: frames)
    }
    func setKeepPitch(_ on: Bool) {
        player.currentItem?.audioTimePitchAlgorithm = on ? .timeDomain : .varispeed
        mpv.setKeepPitch(on)
    }

    /// Audio ("audio") or subtitle ("sub") tracks of the playing video, whichever engine plays it.
    @MainActor func trackChoices(subtitles: Bool) async -> [VideoTrackChoice] {
        if usingMpv {
            let m = mpv
            let list: [MpvTrack] = await withCheckedContinuation { c in
                m.tracks(subtitles ? "sub" : "audio") { c.resume(returning: $0) }
            }
            return list.map { t in
                VideoTrackChoice(id: "mpv-\(t.id)", name: t.name) { if subtitles { m.selectSubtitle(t.id) } else { m.selectAudio(t.id) } }
            }
        }
        let characteristic: AVMediaCharacteristic = subtitles ? .legible : .audible
        let opts = await options(characteristic)
        return opts.enumerated().map { i, o in
            VideoTrackChoice(id: "av-\(i)", name: o.displayName) { [weak self] in
                Task { @MainActor in await self?.select(o, characteristic) }
            }
        }
    }
    @MainActor func subtitlesOff() async {
        if usingMpv { mpv.selectSubtitle(nil) } else { await select(nil, .legible) }
    }

    @MainActor func options(_ characteristic: AVMediaCharacteristic) async -> [AVMediaSelectionOption] {
        guard let item = player.currentItem, let g = try? await item.asset.loadMediaSelectionGroup(for: characteristic) else { return [] }
        return g.options
    }
    @MainActor func select(_ option: AVMediaSelectionOption?, _ characteristic: AVMediaCharacteristic) async {
        guard let item = player.currentItem, let g = try? await item.asset.loadMediaSelectionGroup(for: characteristic) else { return }
        item.select(option, in: g)
    }

    @MainActor func snapshot() async -> CGImage? {
        guard let asset = player.currentItem?.asset else { return nil }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        return try? await gen.image(at: player.currentTime()).image
    }

    func togglePiP() {
        guard !usingMpv, let pip else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() } else { pip.startPictureInPicture() }
    }
}

/// Hosts the AVPlayerLayer.
final class VideoLayerView: NSView {
    private let playerLayer: AVPlayerLayer
    var onDoubleClick: (() -> Void)?
    var onClick: (() -> Void)?

    init(layer playerLayer: AVPlayerLayer) {
        self.playerLayer = playerLayer
        super.init(frame: .zero)
        layer = CALayer()
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() } else { onClick?() }
    }
}

struct VideoSurface: NSViewRepresentable {
    let engine: VideoEngine
    var onClick: () -> Void
    var onDoubleClick: () -> Void
    func makeNSView(context: Context) -> VideoLayerView {
        let v = VideoLayerView(layer: engine.layer)
        v.onClick = onClick
        v.onDoubleClick = onDoubleClick
        return v
    }
    func updateNSView(_ v: VideoLayerView, context: Context) {
        v.onClick = onClick
        v.onDoubleClick = onDoubleClick
    }
}
