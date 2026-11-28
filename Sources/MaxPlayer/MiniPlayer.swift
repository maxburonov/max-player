import SwiftUI
import AppKit

/// A borderless panel cannot become key by default; this one can, so the keyboard shortcuts work in mini mode.
final class MiniPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Buttons react to the first click even when the app is not the active one.
final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The small floating player.
final class MiniPanelController {
    static let shared = MiniPanelController()
    private var panel: NSPanel?
    private var observer: NSObjectProtocol?

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() {
        if isVisible { hide() } else { show() }
    }

    func hide() {
        panel?.orderOut(nil)
        MainWindow.shared.show()
        NSApp.activate(ignoringOtherApps: true)
    }

    func show() {
        let p = PlayerController.shared
        if panel == nil {
            let size = NSSize(width: 540, height: 108)
            let w = MiniPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.isMovableByWindowBackground = true
            w.hidesOnDeactivate = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            MainActor.assumeIsolated {
                let host = ClickThroughHostingView(rootView: MiniView().environmentObject(p).environmentObject(p.clock))
                host.frame = NSRect(origin: .zero, size: size)
                w.contentView = host
            }
            if let screen = NSScreen.main {
                let f = screen.visibleFrame
                w.setFrameOrigin(NSPoint(x: f.maxX - size.width - 24, y: f.minY + 24))
            }
            w.setFrameAutosaveName("MaxPlayerMini")
            panel = w
            observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.applyPrefs()
            }
        }
        applyPrefs()
        panel?.makeKeyAndOrderFront(nil)
        MainWindow.shared.window?.orderOut(nil)
    }

    private func applyPrefs() {
        guard let panel else { return }
        let onTop = UserDefaults.standard.bool(forKey: K.miniOnTop)
        panel.level = onTop ? .floating : .normal
        panel.isFloatingPanel = onTop
        let a = UserDefaults.standard.double(forKey: K.miniOpacity)
        panel.alphaValue = CGFloat(max(0.3, min(1, a == 0 ? 1 : a)))
    }
}

struct MiniView: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    @AppStorage(K.miniWave) private var showWave = true

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                if let img = player.artwork {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                } else {
                    LinearGradient(colors: [player.accent.opacity(0.9), player.accent.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(Circle())
            .onTapGesture(count: 2) { MiniPanelController.shared.hide() }
            .help("Double-click to return to the main window")

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(player.current.map { player.title($0) } ?? "Max Player")
                        .font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(timeString(clock.position)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.secondary)
                }
                if showWave {
                    WaveformView(compact: true).frame(height: 34)
                } else {
                    Slider(value: Binding(get: { player.duration > 0 ? clock.position / player.duration : 0 },
                                          set: { player.seek(to: $0 * player.duration) }), in: 0...1)
                        .controlSize(.small)
                }
            }
            HStack(spacing: 2) {
                miniButton("backward.fill") { player.previous() }
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 40, height: 40).background(Circle().fill(.white)).contentShape(Circle())
                }
                .buttonStyle(.plain)
                miniButton("forward.fill") { player.next() }
                miniButton("arrow.up.left.and.arrow.down.right") { MiniPanelController.shared.hide() }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(width: 520, height: 88)
        // real behind-window blur: SwiftUI materials have nothing to blur in a clear panel
        .background(VisualEffect(material: .hudWindow, blending: .behindWindow).clipShape(Capsule()))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
        .tint(player.accent)
        .padding(10)
        .dropDestination(for: URL.self) { urls, _ in player.add(urls: urls, play: true); return true }
    }

    private func miniButton(_ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.9)).frame(width: 30, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
