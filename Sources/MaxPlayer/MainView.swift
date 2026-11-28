import SwiftUI
import AppKit
import AVFoundation
import MaxCore

enum SettingsPane: String, CaseIterable, Identifiable {
    case general = "General", playback = "Playback", output = "Audio Output", equalizer = "Equalizer", waveform = "Waveform"
    case video = "Video & Subtitles", library = "Library & Files", shortcuts = "Shortcuts", appearance = "Appearance"
    case mini = "Mini Player", updates = "Updates"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .playback: return "play.fill"
        case .output: return "hifispeaker.fill"
        case .equalizer: return "slider.vertical.3"
        case .waveform: return "waveform"
        case .video: return "captions.bubble.fill"
        case .library: return "folder.fill"
        case .shortcuts: return "keyboard.fill"
        case .appearance: return "paintpalette.fill"
        case .mini: return "pip.fill"
        case .updates: return "arrow.down.circle.fill"
        }
    }
    var colorIndex: Int {                      // index into WaveColor
        switch self {
        case .general: return 12
        case .playback: return 3
        case .output: return 7
        case .equalizer: return 1
        case .waveform: return 9
        case .video: return 6
        case .library: return 11
        case .shortcuts: return 8
        case .appearance: return 10
        case .mini: return 5
        case .updates: return 0
        }
    }
}

enum ActiveSheet: Identifiable {
    case converter([Track])
    case tags(Track)
    var id: String {
        switch self {
        case .converter: return "converter"
        case .tags(let t): return "tags-\(t.id)"
        }
    }
}

/// Things several windows share (which settings pane is open, which sheet is up).
final class UIState: ObservableObject {
    static let shared = UIState()
    @Published var pane: SettingsPane = .general
    @Published var sheet: ActiveSheet?
    @Published var showSearch = false
    @Published var showListInVideo = false
    @Published var showList = false                  // audio window: the playlist instead of the cover
}

final class MainWindow {
    static let shared = MainWindow()
    weak var window: NSWindow?
    private var lastVideoMode: Bool?

    /// Audio opens compact, video opens large; each mode remembers the size the user gave it.
    func applyMode(video: Bool) {
        guard let w = window, !w.styleMask.contains(.fullScreen) else { lastVideoMode = video; return }
        let d = UserDefaults.standard
        func key(_ v: Bool) -> String { v ? "windowSizeVideo" : "windowSizeAudioCompact" }
        if let last = lastVideoMode {
            if last == video { return }
            d.set(NSStringFromSize(w.frame.size), forKey: key(last))          // remember the size of the mode we leave
        }
        lastVideoMode = video
        var size = video ? NSSize(width: 1280, height: 760) : NSSize(width: 440, height: 700)
        let least = video ? NSSize(width: 600, height: 400) : NSSize(width: 380, height: 560)
        if let s = d.string(forKey: key(video)) { let saved = NSSizeFromString(s); if saved.width >= least.width, saved.height >= least.height { size = saved } }
        var f = w.frame
        let top = f.maxY
        f.size = size
        f.origin.y = top - size.height                                        // keep the top-left corner where it is
        if let screen = w.screen?.visibleFrame {
            f.size.width = min(f.size.width, screen.width); f.size.height = min(f.size.height, screen.height)
            if f.maxX > screen.maxX { f.origin.x = screen.maxX - f.width }
            if f.minY < screen.minY { f.origin.y = screen.minY }
            if f.minX < screen.minX { f.origin.x = screen.minX }
        }
        w.setFrame(f, display: true, animate: true)
    }

    /// Brings the main window back (also after it was closed or hidden for the mini player).
    func show() {
        let w = window ?? NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true && !($0 is NSPanel) }
        w?.makeKeyAndOrderFront(nil)
    }
}

/// Reports the hosting window and gives it the look of the design (transparent title bar, content under it).
struct WindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            MainWindow.shared.window = w
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isOpaque = false
            w.backgroundColor = .clear
            w.isMovableByWindowBackground = false
            w.setFrameAutosaveName("MaxPlayerMain")
            MainWindow.shared.applyMode(video: PlayerController.shared.isVideo)
        }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

struct MainView: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var ui: UIState
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var scheme

    /// The window material of the system, as Apple's own players: translucent, light or dark with macOS.
    @ViewBuilder private var backdrop: some View {
        VisualEffect(material: .underWindowBackground, blending: .behindWindow)
        Color(nsColor: .windowBackgroundColor).opacity(scheme == .dark ? 0.55 : 0.5)
    }

    var body: some View {
        ZStack {
            backdrop
            if player.isVideo { videoLayout } else { audioLayout }
            toast
        }
        .ignoresSafeArea()
        .background(WindowAccessor())
        .dropDestination(for: URL.self) { urls, _ in
            player.add(urls: urls, play: player.current == nil)
            return true
        }
        .sheet(item: $ui.sheet) { sheet in
            switch sheet {
            case .converter(let tracks): ConverterSheet(tracks: tracks).environmentObject(player)
            case .tags(let track): TagEditorSheet(track: track).environmentObject(player)
            }
        }
        .tint(player.accent)
        .onChange(of: player.isVideo) { _, video in MainWindow.shared.applyMode(video: video) }
    }

    // MARK: audio

    private var audioLayout: some View {
        VStack(spacing: 0) {
            toolbar(overVideo: false)
            CompactAudioView()
        }
    }

    // MARK: video

    private var videoLayout: some View {
        ZStack {
            Color.black
            if player.videoUsesMpv {
                MpvSurface(engine: player.video.mpv, onClick: { player.togglePlay() }, onDoubleClick: { MainWindow.shared.window?.toggleFullScreen(nil) })
            } else {
                VideoSurface(engine: player.video, onClick: { player.togglePlay() }, onDoubleClick: { MainWindow.shared.window?.toggleFullScreen(nil) })
            }
            if player.loading {
                ProgressView().controlSize(.large)
            }
            if let prep = player.videoPrep {
                VStack(spacing: 10) {
                    ProgressView(value: prep).frame(width: 240)
                    Text("Preparing this video for playback…").font(.callout).foregroundStyle(.secondary)
                }
                .padding(20)
                .glassRound(18)
            }
            VStack(spacing: 0) {
                toolbar(overVideo: true)
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(spacing: 2) {
                        SeekBar()
                        TransportBar(embedded: true)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                    .glassRound(26)
                    if ui.showListInVideo {
                        PlaylistView(compact: true)
                            .frame(width: 320, height: 360)
                            .glassRound(22)
                    }
                }
                .padding(16)
            }
            .environment(\.colorScheme, .dark)
        }
    }

    // MARK: toolbar

    private func toolbar(overVideo: Bool) -> some View {
        HStack(spacing: 10) {
            Spacer().frame(width: 70)                                   // the window buttons live here
            if overVideo, let c = player.current {
                HStack(spacing: 8) {
                    Text(player.title(c)).fontWeight(.semibold).lineLimit(1)
                    Text(player.formatLine).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.system(size: 12.5))
                .padding(.horizontal, 14)
                .frame(height: 34)
                .glassCapsule()
            }
            Spacer(minLength: 0)
            if ui.showSearch {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Name or artist", text: $player.search)
                        .textFieldStyle(.plain)
                        .frame(width: overVideo ? 190 : 110)
                    if !player.search.isEmpty {
                        Button { player.search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 12.5))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .glassCapsule()
            }
            if overVideo {
                VideoMenus()
                GlassIconButton(symbol: "camera", help: "Save a snapshot of this frame") { player.saveSnapshot() }
                if !player.videoUsesMpv {
                    GlassIconButton(symbol: "pip.enter", help: "Picture in Picture") { player.video.togglePiP() }
                }
                GlassIconButton(symbol: "list.bullet", help: "Show the playlist", active: ui.showListInVideo) { ui.showListInVideo.toggle() }
                GlassIconButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Full screen") { MainWindow.shared.window?.toggleFullScreen(nil) }
            }
            if !overVideo {
                GlassIconButton(symbol: "list.bullet", help: "Show the playlist", active: ui.showList) { ui.showList.toggle() }
            }
            GlassIconButton(symbol: "plus", help: "Open files or folders") { player.openPanel() }
            GlassIconButton(symbol: "magnifyingglass", help: "Search this playlist", active: ui.showSearch) {
                ui.showSearch.toggle()
                if !ui.showSearch { player.search = "" }
            }
            GlassIconButton(symbol: "slider.vertical.3", help: "Equalizer", active: UserDefaults.standard.bool(forKey: K.eqEnabled)) {
                ui.pane = .equalizer
                openSettings()
            }
            GlassIconButton(symbol: "pip", help: "Mini player") { MiniPanelController.shared.toggle() }
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: 54)
    }

    // MARK: messages

    @ViewBuilder private var toast: some View {
        if let m = player.message {
            VStack {
                Text(m)
                    .font(.system(size: 12.5))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .glassCapsule()
                    .padding(.top, 60)
                    .onTapGesture { player.message = nil }
                Spacer()
            }
            .transition(.opacity)
            .task(id: m) {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if player.message == m { player.message = nil }
            }
        }
    }
}

/// Audio and subtitle track menus of the playing video.
struct VideoMenus: View {
    @EnvironmentObject var player: PlayerController
    @LocalState private var audioOptions: [VideoTrackChoice] = []
    @LocalState private var subtitleOptions: [VideoTrackChoice] = []

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(audioOptions) { o in Button(o.name) { o.select() } }
                if audioOptions.count < 2 { Text("One audio track") }
            } label: { Text("Audio").padding(.horizontal, 12).frame(height: 34).contentShape(Capsule()) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().glassCapsule()
            Menu {
                Button("Off") { Task { await player.video.subtitlesOff() } }
                ForEach(subtitleOptions) { o in Button(o.name) { o.select() } }
                if subtitleOptions.isEmpty { Text("No subtitles in this file") }
            } label: { Text("Subtitles").padding(.horizontal, 12).frame(height: 34).contentShape(Capsule()) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().glassCapsule()
        }
        .font(.system(size: 12.5))
        .task(id: player.videoReady) {
            guard player.videoReady else { audioOptions = []; subtitleOptions = []; return }
            audioOptions = await player.video.trackChoices(subtitles: false)
            subtitleOptions = await player.video.trackChoices(subtitles: true)
        }
    }
}

func keyName(_ k: Int) -> String { String(cString: mc_key_name(Int32(k))) }
func keyCamelot(_ k: Int) -> String { String(cString: mc_key_camelot(Int32(k))) }

/// The system colours to choose the waveform colour from.
struct ColorPicker16: View {
    @EnvironmentObject var player: PlayerController
    @AppStorage(K.waveColor) private var waveColor = WaveColor.blue
    @AppStorage(K.colorPerTrack) private var perTrack = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Waveform colour").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(WaveColor.names[player.waveColorIndex]).font(.system(size: 12, weight: .medium))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 8), count: 7), spacing: 8) {
                ForEach(0..<WaveColor.count, id: \.self) { i in
                    Circle().fill(WaveColor.color(i)).frame(width: 24, height: 24)
                        .overlay(Circle().strokeBorder(.white, lineWidth: player.waveColorIndex == i ? 2 : 0).padding(-3))
                        .onTapGesture {
                            if perTrack, let c = player.current { player.setColor(i, for: [c]) } else { waveColor = i }
                        }
                        .help(WaveColor.names[i])
                }
            }
            Toggle("A colour for every track", isOn: $perTrack).toggleStyle(.checkbox).font(.system(size: 12))
            if let c = player.current, player.meta[c.path]?.color != nil {
                Button("Use the automatic colour for this track") { player.setColor(nil, for: [c]) }.controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}

/// Times and markers under the waveform.
struct TimeRow: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    var body: some View {
        HStack {
            Text(timeString(clock.position)).fontWeight(.semibold)
            Spacer()
            Text(timeString(clock.position - player.duration)).foregroundStyle(.secondary)
        }
        .font(.system(size: 11.5).monospacedDigit())
    }
}

/// Plain seek line for videos (no waveform there): time, slider, time left.
struct SeekBar: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    var body: some View {
        HStack(spacing: 10) {
            Text(timeString(clock.position)).fontWeight(.semibold).frame(minWidth: 44, alignment: .leading)
            Slider(value: Binding(get: { player.duration > 0 ? min(1, max(0, clock.position / player.duration)) : 0 },
                                  set: { player.seek(to: $0 * player.duration) }), in: 0...1)
                .controlSize(.small)
            Text(timeString(clock.position - player.duration)).foregroundStyle(.secondary).frame(minWidth: 48, alignment: .trailing)
        }
        .font(.system(size: 11.5).monospacedDigit())
    }
}

struct MarkerBar: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    @LocalState private var renaming: Marker? = nil
    @LocalState private var newName = ""

    var body: some View {
        HStack(spacing: 8) {
            Text(timeString(clock.position)).fontWeight(.semibold).frame(minWidth: 40, alignment: .leading)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(player.markers) { m in
                        Button { player.seek(to: m.time) } label: {
                            Text(m.name).font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Capsule().fill(Color.teal.opacity(0.22)))
                                .foregroundStyle(Color.teal)
                        }
                        .buttonStyle(.plain)
                        .help(timeString(m.time, tenths: true))
                        .contextMenu {
                            Button("Rename…") { newName = m.name; renaming = m }
                            Button("Remove") { player.removeMarker(m.id) }
                        }
                    }
                    if player.loopA != nil, player.loopB != nil {
                        Button { player.toggleLoop() } label: {
                            Text("Loop \(timeString(player.loopA ?? 0, tenths: true)) – \(timeString(player.loopB ?? 0, tenths: true))")
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Capsule().fill(player.accent.opacity(player.loopOn ? 0.3 : 0.12)))
                                .foregroundStyle(player.loopOn ? Color.primary : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Export as WAV 16-bit…") { player.exportLoop(bits: 16) }
                            Button("Export as WAV 24-bit…") { player.exportLoop(bits: 24) }
                            Button("Export as WAV 32-bit float…") { player.exportLoop(bits: 32) }
                            Divider()
                            Button("Clear Loop") { player.clearLoop() }
                        }
                    }
                }
            }
            Text(timeString(clock.position - player.duration)).foregroundStyle(.secondary).frame(minWidth: 44, alignment: .trailing)
        }
        .font(.system(size: 11.5).monospacedDigit())
        .frame(height: 20)
        .alert("Rename marker", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let m = renaming { player.renameMarker(m.id, newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }
}
