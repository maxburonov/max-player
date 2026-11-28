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
    var colorIndex: Int {
        switch self {
        case .general: return 14
        case .playback: return 4
        case .output: return 7
        case .equalizer: return 1
        case .waveform: return 9
        case .video: return 6
        case .library: return 12
        case .shortcuts: return 13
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
}

final class MainWindow {
    static let shared = MainWindow()
    weak var window: NSWindow?
    private var lastVideoMode: Bool?

    /// Audio opens compact, video opens large; each mode remembers the size the user gave it.
    func applyMode(video: Bool) {
        guard let w = window, !w.styleMask.contains(.fullScreen) else { lastVideoMode = video; return }
        let d = UserDefaults.standard
        func key(_ v: Bool) -> String { v ? "windowSizeVideo" : "windowSizeAudio" }
        if let last = lastVideoMode {
            if last == video { return }
            d.set(NSStringFromSize(w.frame.size), forKey: key(last))          // remember the size of the mode we leave
        }
        lastVideoMode = video
        var size = video ? NSSize(width: 1280, height: 760) : NSSize(width: 900, height: 600)
        if let s = d.string(forKey: key(video)) { let saved = NSSizeFromString(s); if saved.width >= 600, saved.height >= 400 { size = saved } }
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

    /// Deep dark glass with a glow of the track colour, instead of flat grey.
    @ViewBuilder private var backdrop: some View {
        VisualEffect(material: .underWindowBackground, blending: .behindWindow)
        if scheme == .dark {
            Color(red: 0.05, green: 0.05, blue: 0.065).opacity(0.80)
            RadialGradient(colors: [player.accent.opacity(0.34), .clear], center: UnitPoint(x: 0.08, y: 0.0), startRadius: 0, endRadius: 560)
            RadialGradient(colors: [player.accent.opacity(0.16), .clear], center: UnitPoint(x: 1.0, y: 1.0), startRadius: 0, endRadius: 520)
        } else {
            Color(nsColor: .windowBackgroundColor).opacity(0.6)
            RadialGradient(colors: [player.accent.opacity(0.20), .clear], center: UnitPoint(x: 0.08, y: 0.0), startRadius: 0, endRadius: 560)
        }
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
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                toolbar(overVideo: false)
                HeroView()
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
                WaveformView()
                    .frame(height: 125)
                    .padding(.horizontal, 24)
                MarkerBar()
                    .padding(.horizontal, 24)
                    .padding(.top, 4)
                PlaylistView()
                    .padding(.top, 8)
            }
            TransportBar()
                .padding(.bottom, 16)
        }
    }

    // MARK: video

    private var videoLayout: some View {
        ZStack {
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
                        .frame(width: 190)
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
        .overlay {
            if !overVideo {
                Text("Max Player").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).allowsHitTesting(false)
            }
        }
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

// MARK: - Hero (cover, title, facts)

struct HeroView: View {
    @EnvironmentObject var player: PlayerController
    @LocalState private var showColors = false
    @AppStorage(K.showLoudness) private var showLoudness = true

    var body: some View {
        HStack(spacing: 16) {
            cover
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current.map { player.title($0) } ?? "Drop files here or press +")
                    .font(.system(size: 22, weight: .bold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                facts.padding(.top, 6)
            }
            Spacer(minLength: 8)
            if player.bTrack != nil { abBox }
            if player.current != nil {
                Button { showColors.toggle() } label: {
                    Circle().fill(player.accent).frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glass(Circle())
                .help("Waveform colour")
                .popover(isPresented: $showColors, arrowEdge: .bottom) { ColorPicker16().environmentObject(player) }
                LevelMeter().frame(height: 72)
            }
        }
    }

    private var subtitle: String {
        guard let c = player.current else { return "WAV, AIFF, FLAC, MP3, AAC, OGG, MP4, MOV, MKV and more" }
        let m = player.meta[c.path]
        let parts = [m?.artist, m?.album].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? c.url.deletingLastPathComponent().lastPathComponent : parts.joined(separator: " — ")
    }

    private var cover: some View {
        ZStack {
            if let img = player.artwork {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [player.accent.opacity(0.9), player.accent.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note").font(.system(size: 30, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(width: 84, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
        .shadow(color: player.accent.opacity(0.45), radius: 16, y: 6)
    }

    @ViewBuilder private var facts: some View {
        if let c = player.current {
            let m = player.meta[c.path]
            HStack(spacing: 6) {
                Text(player.formatLine)
                if showLoudness, let l = m?.lufs, l > -150 {
                    Text("·")
                    Text(dbString(l, unit: "LUFS")).foregroundStyle(player.accent).fontWeight(.semibold)
                    if let tp = m?.truePeak {
                        Text("·")
                        Text(dbString(tp, unit: "dBTP")).foregroundStyle(tp > -0.1 ? Color.red : Color.secondary)
                    }
                }
                if let n = m?.clips?.count, n > 0 {
                    Text("·"); Text("\(n / 2) clipped").foregroundStyle(.red)
                }
                if player.decoding { ProgressView().controlSize(.mini).padding(.leading, 4) }
            }
            .font(.system(size: 12))
            .foregroundStyle(.tertiary)
            .lineLimit(1)
        }
    }

    private var abBox: some View {
        HStack(spacing: 8) {
            Button { player.toggleAB() } label: {
                HStack(spacing: 0) {
                    Text("A").frame(width: 30, height: 26).background(player.bActive ? Color.clear : player.accent).foregroundStyle(player.bActive ? Color.secondary : Color.white)
                    Text("B").frame(width: 30, height: 26).background(player.bActive ? player.accent : Color.clear).foregroundStyle(player.bActive ? Color.white : Color.secondary)
                }
                .font(.system(size: 12, weight: .bold))
                .clipShape(Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Switch between A (this file) and B (Tab)")
            VStack(alignment: .leading, spacing: 1) {
                Text(player.bTrack.map { "B: \(player.title($0))" } ?? "").font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                Toggle(isOn: Binding(get: { player.gainMatch }, set: { player.gainMatch = $0; player.applyGainMatch() })) {
                    Text(player.gainMatch && !player.gainMatchText.isEmpty ? "Gain match (\(player.gainMatchText))" : "Gain match")
                }
                .toggleStyle(.checkbox).controlSize(.small).font(.system(size: 11))
            }
            .frame(maxWidth: 190, alignment: .leading)
            Button { player.clearB() } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary).help("End the comparison")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .glassRound(16)
    }
}

func keyName(_ k: Int) -> String { String(cString: mc_key_name(Int32(k))) }
func keyCamelot(_ k: Int) -> String { String(cString: mc_key_camelot(Int32(k))) }

/// The 16 colours.
struct ColorPicker16: View {
    @EnvironmentObject var player: PlayerController
    @AppStorage(K.waveColor) private var waveColor = 9
    @AppStorage(K.colorPerTrack) private var perTrack = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Waveform colour").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(WaveColor.names[player.waveColorIndex]).font(.system(size: 12, weight: .medium))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 8), count: 8), spacing: 8) {
                ForEach(0..<16, id: \.self) { i in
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
