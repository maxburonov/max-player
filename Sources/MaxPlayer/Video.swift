import AppKit
import AVFoundation
import AVKit
import SwiftUI

/// Picture playback (AVPlayer). The sound of a video also goes through AVPlayer.
final class VideoEngine: NSObject {
    let player = AVPlayer()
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

    var hasItem: Bool { player.currentItem != nil }
    var position: Double {
        let s = player.currentTime().seconds
        return s.isFinite ? max(0, s) : 0
    }
    var duration: Double {
        guard let d = player.currentItem?.duration.seconds, d.isFinite else { return 0 }
        return d
    }

    /// `temporary` is removed again when another file is loaded (a converted copy in the cache).
    func load(_ url: URL, temporary: Bool, keepPitch: Bool) {
        unload()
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
        if let o = endObserver { NotificationCenter.default.removeObserver(o); endObserver = nil }
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let t = tempFile { try? FileManager.default.removeItem(at: t); tempFile = nil }
    }

    func play(rate: Double) { player.rate = Float(max(0.25, min(4.0, rate))) }
    func pause() { player.pause() }
    func seek(_ seconds: Double) {
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func step(_ frames: Int) {
        player.pause()
        player.currentItem?.step(byCount: frames)
    }
    func setKeepPitch(_ on: Bool) { player.currentItem?.audioTimePitchAlgorithm = on ? .timeDomain : .varispeed }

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
        guard let pip else { return }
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
