import AppKit
import SwiftUI

/// The waveform: one smooth filled shape per lane, true min/max per screen pixel (deep zoom reads the samples).
/// Click or drag = seek, Shift-drag = loop, scroll / pinch = zoom, double-click = show everything.
final class WaveformNSView: NSView {
    weak var player: PlayerController?
    var color: NSColor = .controlAccentColor
    var stereoSplit = false
    var showClipping = true
    var showMarkers = true
    var compact = false                     // mini player / video strip: no labels, no zoom

    private var viewStart: Double = 0       // visible range in seconds; end <= start means "everything"
    private var viewEnd: Double = 0
    private var trackID: UUID?
    private var mn: [Float] = []
    private var mx: [Float] = []
    private var rm: [Float] = []
    private var loopAnchor: Double?
    private var menuTime: Double = 0

    private var userMoved = false           // the user zoomed or panned away from the playhead: do not pull the view back
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func sync(track: UUID?) {
        if track != trackID { trackID = track; viewStart = 0; viewEnd = 0; userMoved = false }
        followPlayhead()
        needsDisplay = true
    }

    private var total: Double { max(player?.duration ?? 0, 0.001) }
    private var range: (Double, Double) {
        let d = total
        if viewEnd <= viewStart { return (0, d) }
        return (max(0, viewStart), min(d, viewEnd))
    }
    private var zoomed: Bool { viewEnd > viewStart }
    private func time(at x: CGFloat) -> Double {
        let (a, b) = range
        return a + Double(max(0, min(bounds.width, x)) / max(1, bounds.width)) * (b - a)
    }
    private func x(of t: Double) -> CGFloat {
        let (a, b) = range
        return CGFloat((t - a) / max(1e-9, b - a)) * bounds.width
    }

    private func followPlayhead() {
        guard zoomed, let p = player, p.isPlaying, loopAnchor == nil else { return }
        let pos = p.clock.position
        if pos >= viewStart && pos <= viewEnd { userMoved = false; return }
        if userMoved { return }
        let span = viewEnd - viewStart
        viewStart = max(0, min(total - span, pos - span * 0.1))
        viewEnd = viewStart + span
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let p = player else { return }
        let w = bounds.width, h = bounds.height
        guard w > 2, h > 2 else { return }
        let (t0, t1) = range
        let scale = window?.backingScaleFactor ?? 2
        let cols = max(2, Int(w * scale))
        if mn.count != cols { mn = [Float](repeating: 0, count: cols); mx = [Float](repeating: 0, count: cols); rm = [Float](repeating: 0, count: cols) }
        let rest = NSColor.labelColor.withAlphaComponent(0.24).cgColor
        let pos = p.clock.position
        let px = x(of: pos)
        let hasAudio = p.audio != nil

        // loop region behind the wave
        if let a = p.loopA, let b = p.loopB, b > a {
            let xa = x(of: a), xb = x(of: b)
            ctx.setFillColor(color.withAlphaComponent(p.loopOn ? 0.16 : 0.07).cgColor)
            ctx.fill(CGRect(x: xa, y: 0, width: max(1, xb - xa), height: h))
            ctx.setFillColor(color.withAlphaComponent(p.loopOn ? 0.9 : 0.45).cgColor)
            ctx.fill(CGRect(x: xa, y: 0, width: 1.5, height: h))
            ctx.fill(CGRect(x: xb - 1.5, y: 0, width: 1.5, height: h))
        }

        let lanes: [(Int, CGFloat, CGFloat)] = stereoSplit ? [(0, 0, h / 2), (1, h / 2, h / 2)] : [(-1, 0, h)]
        for (channel, top, laneH) in lanes {
            let mid = top + laneH / 2
            let amp = laneH / 2 - (compact ? 2 : 4)
            let thin = 0.5 / scale
            guard hasAudio, p.peaks(from: t0, to: t1, columns: cols, channel: channel, min: &mn, max: &mx) else {
                ctx.setFillColor(rest)
                ctx.fill(CGRect(x: 0, y: mid - thin, width: w, height: thin * 2))
                continue
            }
            // Two layers, like a mastering meter: the faint outline is the peaks, the solid body is the RMS.
            // A loud master is a flat block when only the peaks are drawn; the body shows where it breathes.
            let hasRMS = p.rmsColumns(from: t0, to: t1, columns: cols, channel: channel, into: &rm)
            let outline = CGMutablePath()
            outline.move(to: CGPoint(x: 0, y: mid - max(CGFloat(mx[0]) * amp, thin)))
            for i in 1..<cols {
                outline.addLine(to: CGPoint(x: CGFloat(i) / scale, y: mid - max(CGFloat(mx[i]) * amp, thin)))
            }
            for i in stride(from: cols - 1, through: 0, by: -1) {
                outline.addLine(to: CGPoint(x: CGFloat(i) / scale, y: mid - min(CGFloat(mn[i]) * amp, -thin)))
            }
            outline.closeSubpath()

            var body = outline
            if hasRMS {
                // the body is drawn a little larger than the true RMS (x1.5, never past the peaks) so quiet music stays readable
                let g: Float = 1.5
                let b = CGMutablePath()
                func bodyTop(_ i: Int) -> CGFloat { mid - max(CGFloat(min(mx[i], rm[i] * g)) * amp, thin) }
                func bodyBottom(_ i: Int) -> CGFloat { mid + max(CGFloat(min(-mn[i], rm[i] * g)) * amp, thin) }
                b.move(to: CGPoint(x: 0, y: bodyTop(0)))
                for i in 1..<cols { b.addLine(to: CGPoint(x: CGFloat(i) / scale, y: bodyTop(i))) }
                for i in stride(from: cols - 1, through: 0, by: -1) { b.addLine(to: CGPoint(x: CGFloat(i) / scale, y: bodyBottom(i))) }
                b.closeSubpath()
                body = b
            }
            let hasBody = hasRMS
            // not yet played: outline faint, body stronger
            ctx.addPath(outline)
            ctx.setFillColor(NSColor.labelColor.withAlphaComponent(hasBody ? 0.12 : 0.24).cgColor)
            ctx.fillPath()
            if hasBody {
                ctx.addPath(body)
                ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.34).cgColor)
                ctx.fillPath()
            }
            if px > 0 {
                // played part: the outline in a light tint of the colour, the body in the colour itself
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: top, width: min(w, px), height: laneH))
                if hasBody {
                    ctx.addPath(outline)
                    ctx.setFillColor(color.withAlphaComponent(0.38).cgColor)
                    ctx.fillPath()
                }
                ctx.addPath(body)
                ctx.setFillColor(color.cgColor)
                ctx.fillPath()
                ctx.restoreGState()
            }
        }

        // clipped stretches
        if showClipping, !compact, let clips = p.currentMeta?.clips, clips.count >= 2 {
            ctx.setFillColor(NSColor.systemRed.cgColor)
            var i = 0
            while i + 1 < clips.count {
                if clips[i + 1] >= t0, clips[i] <= t1 {
                    let xa = x(of: clips[i]), xb = x(of: clips[i + 1])
                    ctx.fill(CGRect(x: xa, y: 0, width: max(1.5, xb - xa), height: 3))
                }
                i += 2
            }
        }

        // markers
        if showMarkers, !compact {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.black]
            for m in p.markers where m.time >= t0 && m.time <= t1 {
                let mxp = x(of: m.time)
                ctx.setFillColor(NSColor.systemTeal.cgColor)
                ctx.fill(CGRect(x: mxp, y: 0, width: 1, height: h))
                let s = NSAttributedString(string: m.name, attributes: attrs)
                let size = s.size()
                let r = CGRect(x: mxp, y: 6, width: size.width + 10, height: size.height + 2)
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil))
                ctx.fillPath()
                s.draw(at: CGPoint(x: mxp + 5, y: 7))
            }
        }

        // playhead
        if px >= -1, px <= w + 1, hasAudio || p.isVideo {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 4, color: NSColor.black.withAlphaComponent(0.25).cgColor)
            ctx.setFillColor(NSColor.labelColor.cgColor)
            ctx.addPath(CGPath(roundedRect: CGRect(x: px - 1, y: 0, width: 2, height: h), cornerWidth: 1, cornerHeight: 1, transform: nil))
            ctx.fillPath()
            ctx.restoreGState()
        }

        // zoom indicator
        if zoomed, !compact {
            let d = total
            ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.12).cgColor)
            ctx.fill(CGRect(x: 0, y: h - 2, width: w, height: 2))
            ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.5).cgColor)
            ctx.fill(CGRect(x: CGFloat(t0 / d) * w, y: h - 2, width: max(4, CGFloat((t1 - t0) / d) * w), height: 2))
        }
    }

    // MARK: Mouse

    override func mouseDown(with e: NSEvent) {
        guard let p = player, p.current != nil else { return }
        let pt = convert(e.locationInWindow, from: nil)
        if e.clickCount == 2, !compact { viewStart = 0; viewEnd = 0; userMoved = false; needsDisplay = true; return }
        if e.modifierFlags.contains(.shift), !compact {
            loopAnchor = time(at: pt.x)
        } else {
            p.seek(to: time(at: pt.x))
        }
        needsDisplay = true
    }
    override func mouseDragged(with e: NSEvent) {
        guard let p = player, p.current != nil else { return }
        let t = time(at: convert(e.locationInWindow, from: nil).x)
        if let a = loopAnchor {
            if abs(t - a) > 0.03 { p.loopA = min(a, t); p.loopB = max(a, t) }
        } else {
            p.seek(to: t)
        }
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        if let a = loopAnchor, let p = player {
            let t = time(at: convert(e.locationInWindow, from: nil).x)
            if abs(t - a) > 0.03 { p.setLoop(a, t) }
            loopAnchor = nil
        }
        needsDisplay = true
    }

    private func zoom(by factor: Double, around t: Double) {
        let d = total
        let (a, b) = range
        var span = (b - a) * factor
        span = max(0.05, min(d, span))
        if span >= d * 0.999 { viewStart = 0; viewEnd = 0; userMoved = false; needsDisplay = true; return }
        let k = (t - a) / max(1e-9, b - a)
        var s = t - span * k
        s = max(0, min(d - span, s))
        viewStart = s; viewEnd = s + span
        userMoved = true
        needsDisplay = true
    }
    override func scrollWheel(with e: NSEvent) {
        guard !compact, player?.current != nil else { super.scrollWheel(with: e); return }
        let pt = convert(e.locationInWindow, from: nil)
        if abs(e.scrollingDeltaY) >= abs(e.scrollingDeltaX) {
            let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY * 0.01 : e.scrollingDeltaY * 0.1
            zoom(by: exp(-Double(dy)), around: time(at: pt.x))
        } else if zoomed {
            let span = viewEnd - viewStart
            let shift = -Double(e.scrollingDeltaX) / Double(max(1, bounds.width)) * span * (e.hasPreciseScrollingDeltas ? 1 : 8)
            let s = max(0, min(total - span, viewStart + shift))
            viewStart = s; viewEnd = s + span
            userMoved = true
            needsDisplay = true
        }
    }
    override func magnify(with e: NSEvent) {
        guard !compact else { return }
        let pt = convert(e.locationInWindow, from: nil)
        zoom(by: 1.0 / max(0.2, 1.0 + Double(e.magnification)), around: time(at: pt.x))
    }

    // MARK: Context menu

    override func menu(for e: NSEvent) -> NSMenu? {
        guard !compact, let p = player, p.current != nil else { return nil }
        menuTime = time(at: convert(e.locationInWindow, from: nil).x)
        let m = NSMenu()
        func add(_ title: String, _ sel: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: enabled ? sel : nil, keyEquivalent: "")
            item.target = self
            m.addItem(item)
        }
        add("Add Marker Here", #selector(menuAddMarker))
        if let near = p.markers.first(where: { abs(x(of: $0.time) - x(of: menuTime)) < 8 }) {
            let item = NSMenuItem(title: "Remove Marker “\(near.name)”", action: #selector(menuRemoveMarker(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = near.id
            m.addItem(item)
        }
        m.addItem(.separator())
        add("Set Loop Start Here", #selector(menuLoopStart))
        add("Set Loop End Here", #selector(menuLoopEnd))
        add(p.loopOn ? "Turn Loop Off" : "Turn Loop On", #selector(menuToggleLoop), enabled: p.loopA != nil && p.loopB != nil)
        add("Clear Loop", #selector(menuClearLoop), enabled: p.loopA != nil || p.loopB != nil)
        add("Export Loop as WAV (24-bit)…", #selector(menuExportLoop), enabled: p.loopA != nil && p.loopB != nil && !p.isVideo)
        m.addItem(.separator())
        add("Show Whole File", #selector(menuFit), enabled: zoomed)
        return m
    }
    @objc private func menuAddMarker() { player?.seek(to: menuTime); player?.addMarker() }
    @objc private func menuRemoveMarker(_ sender: NSMenuItem) { if let id = sender.representedObject as? UUID { player?.removeMarker(id) } }
    @objc private func menuLoopStart() { player?.seek(to: menuTime); player?.setLoopStart() }
    @objc private func menuLoopEnd() {
        guard let p = player else { return }
        let a = p.loopA ?? 0
        if menuTime > a + 0.02 { p.setLoop(a, menuTime) }
    }
    @objc private func menuToggleLoop() { player?.toggleLoop() }
    @objc private func menuClearLoop() { player?.clearLoop() }
    @objc private func menuExportLoop() { player?.exportLoop(bits: 24) }
    @objc private func menuFit() { viewStart = 0; viewEnd = 0; userMoved = false; needsDisplay = true }
}

struct WaveformView: NSViewRepresentable {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    var compact = false
    @AppStorage(K.stereoSplit) private var stereoSplit = false
    @AppStorage(K.showClipping) private var showClipping = true
    @AppStorage(K.showMarkers) private var showMarkers = true

    func makeNSView(context: Context) -> WaveformNSView {
        let v = WaveformNSView()
        v.player = player
        return v
    }
    func updateNSView(_ v: WaveformNSView, context: Context) {
        _ = clock.position; _ = clock.peaksVersion          // redraw whenever the clock publishes
        v.player = player
        v.color = player.waveNS
        v.stereoSplit = stereoSplit && !compact
        v.showClipping = showClipping
        v.showMarkers = showMarkers
        v.compact = compact
        v.sync(track: player.current?.id)
    }
}

/// Small waveform of a playlist row, from the stored overview.
struct ThumbWave: View {
    let overview: [Int8]?
    var progress: Double = 0
    var color: Color = .accentColor

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height, mid = h / 2, amp = h / 2 - 1
            guard let ov = overview, ov.count >= 4 else {
                ctx.fill(Path(CGRect(x: 0, y: mid - 0.5, width: w, height: 1)), with: .color(.primary.opacity(0.18)))
                return
            }
            let n = ov.count / 2
            var path = Path()
            for i in 0..<n {
                let x = CGFloat(i) / CGFloat(n - 1) * w
                let y = mid - max(CGFloat(ov[i * 2 + 1]) / 127 * amp, 0.5)
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            for i in stride(from: n - 1, through: 0, by: -1) {
                let x = CGFloat(i) / CGFloat(n - 1) * w
                path.addLine(to: CGPoint(x: x, y: mid - min(CGFloat(ov[i * 2]) / 127 * amp, -0.5)))
            }
            path.closeSubpath()
            ctx.fill(path, with: .color(.primary.opacity(0.26)))
            if progress > 0 {
                var c = ctx
                c.clip(to: Path(CGRect(x: 0, y: 0, width: w * min(1, progress), height: h)))
                c.fill(path, with: .color(color))
            }
        }
    }
}

/// The thumbnail of the playing row follows the playhead; only this small view observes the clock.
struct PlayingThumb: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    let overview: [Int8]?
    var body: some View {
        ThumbWave(overview: overview, progress: player.duration > 0 ? clock.position / player.duration : 0, color: Color(nsColor: player.waveNS))
    }
}

/// Peak meter (two thin bars).
struct LevelMeter: View {
    @EnvironmentObject var clock: PlaybackClock
    var body: some View {
        HStack(spacing: 3) {
            bar(clock.peakL)
            bar(clock.peakR)
        }
        .frame(width: 13)
    }
    private func bar(_ v: Float) -> some View {
        GeometryReader { g in
            let db = v > 0.00001 ? 20 * log10(Double(v)) : -60
            let f = CGFloat(max(0, min(1, (db + 48) / 48)))
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.1))
                RoundedRectangle(cornerRadius: 2)
                    .fill(LinearGradient(stops: [.init(color: .green, location: 0), .init(color: .green, location: 0.75),
                                                 .init(color: .yellow, location: 0.9), .init(color: .red, location: 1)],
                                         startPoint: .bottom, endPoint: .top))
                    .mask(alignment: .bottom) { Rectangle().frame(height: g.size.height * f) }
            }
        }
    }
}
