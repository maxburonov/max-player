import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var ui: UIState

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding<SettingsPane?>(get: { ui.pane }, set: { if let v = $0 { ui.pane = v } })) {
                ForEach(SettingsPane.allCases) { pane in
                    HStack(spacing: 9) {
                        Image(systemName: pane.symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(WaveColor.color(pane.colorIndex)))
                        Text(pane.rawValue)
                    }
                    .padding(.vertical, 2)
                    .tag(pane)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 210)
            Divider()
            Group {
                switch ui.pane {
                case .general: GeneralPane()
                case .playback: PlaybackPane()
                case .output: OutputPane()
                case .equalizer: EqualizerPane()
                case .waveform: WaveformPane()
                case .video: VideoPane()
                case .library: LibraryPane()
                case .shortcuts: ShortcutsPane()
                case .appearance: AppearancePane()
                case .mini: MiniPane()
                case .updates: UpdatesPane()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 820, height: 580)
        .tint(player.accent)
    }
}

private struct PaneForm<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 17, weight: .bold)).padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 2)
            Form { content() }.formStyle(.grouped)
        }
    }
}

// MARK: General

private struct GeneralPane: View {
    @AppStorage(K.restoreSession) private var restore = true
    @AppStorage(K.analyzeInBackground) private var analyze = true
    @AppStorage(K.confirmRemove) private var confirmRemove = false
    @EnvironmentObject var player: PlayerController
    @LocalState private var note = ""

    var body: some View {
        PaneForm(title: "General") {
            Section {
                Toggle("Reopen the playlists of the last session", isOn: $restore)
                Toggle("Analyse files in the background (waveform, loudness)", isOn: Binding(get: { analyze }, set: { analyze = $0; if $0 { player.scheduleAnalysis() } }))
                Toggle("Ask before removing tracks from a playlist", isOn: $confirmRemove)
            }
            Section("Default player") {
                LabeledContent("Audio files") { Button("Open with Max Player") { makeDefault(MediaKind.audio) } }
                LabeledContent("Video files") { Button("Open with Max Player") { makeDefault(MediaKind.video) } }
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Section("About") {
                LabeledContent("Version", value: appVersion)
                LabeledContent("Settings and library") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Storage.folder]) }
                }
            }
        }
    }

    private func makeDefault(_ exts: Set<String>) {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else { note = "This works from the built app (Max Player.app), not from a debug run."; return }
        var count = 0
        for e in exts {
            guard let type = UTType(filenameExtension: e) else { continue }
            count += 1
            NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type) { _ in }
        }
        note = "Asked macOS to open \(count) file types with Max Player. macOS may ask you to confirm."
    }
}

// MARK: Playback

private struct PlaybackPane: View {
    @EnvironmentObject var player: PlayerController
    @AppStorage(K.gapless) private var gapless = true
    @AppStorage(K.crossfade) private var crossfade = 0.0
    @AppStorage(K.rememberPosition) private var rememberPosition = false
    @AppStorage(K.afterPlaylist) private var afterPlaylist = 0
    @AppStorage(K.openIn) private var openIn = 0
    @AppStorage(K.normalization) private var normalization = 0
    @AppStorage(K.showLoudness) private var showLoudness = true
    @AppStorage(K.preventClipping) private var preventClipping = true
    @AppStorage(K.keepPitch) private var keepPitch = true
    @AppStorage(K.speedStep) private var speedStep = 5
    @AppStorage(K.seekStep) private var seekStep = 5.0
    @AppStorage(K.snapLoop) private var snapLoop = true
    @AppStorage(K.rememberLoops) private var rememberLoops = true

    var body: some View {
        PaneForm(title: "Playback") {
            Section {
                Toggle("Gapless playback", isOn: Binding(get: { gapless }, set: { gapless = $0; player.invalidateNext(); player.prepareNext() }))
                LabeledContent("Crossfade") {
                    HStack {
                        Text(crossfade == 0 ? "Off" : String(format: "%.0f s", crossfade)).monospacedDigit().foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
                        Slider(value: $crossfade, in: 0...12, step: 1).frame(width: 170)
                    }
                }
                Toggle("Remember the position in every file", isOn: $rememberPosition)
                Picker("When the playlist ends", selection: $afterPlaylist) {
                    Text("Stop").tag(0); Text("Start again").tag(1)
                }
                Picker("Opened files", selection: $openIn) {
                    Text("Replace the playlist").tag(0); Text("Are added to the playlist").tag(2); Text("Go to a new playlist").tag(1)
                }
            }
            Section("Loudness") {
                Picker("Volume normalization", selection: $normalization) {
                    Text("Off").tag(0); Text("−14 LUFS (streaming)").tag(-14); Text("−16 LUFS").tag(-16); Text("−23 LUFS (broadcast)").tag(-23)
                }
                Toggle("Never raise a file into clipping", isOn: $preventClipping).disabled(normalization == 0)
                Toggle("Show LUFS and true peak", isOn: $showLoudness)
                Text("Normalization uses the measured loudness of each file and applies from the next time the file starts. With it off (and volume at maximum, speed normal, equalizer off) the samples reach the output unchanged.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Speed and seeking") {
                Toggle("Keep the pitch when the speed changes", isOn: Binding(get: { keepPitch }, set: { keepPitch = $0; player.applySpeed() }))
                Picker("Speed step", selection: $speedStep) {
                    Text("1%").tag(1); Text("5%").tag(5); Text("10%").tag(10); Text("25%").tag(25)
                }
                LabeledContent("Seek step") {
                    HStack {
                        Text(String(format: "%.0f s", seekStep)).monospacedDigit().foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
                        Slider(value: $seekStep, in: 1...30, step: 1).frame(width: 170)
                    }
                }
            }
            Section("Loop and markers") {
                Toggle("Snap loop points to zero crossings", isOn: $snapLoop)
                Toggle("Remember the loop of every file", isOn: $rememberLoops)
            }
        }
    }
}

// MARK: Audio output

private struct OutputPane: View {
    @EnvironmentObject var player: PlayerController
    @AppStorage(K.outputDevice) private var device = ""
    @AppStorage(K.matchSampleRate) private var match = true
    @AppStorage(K.exclusiveMode) private var exclusive = false
    @LocalState private var devices: [OutputDevice] = []
    @LocalState private var tick = 0
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        PaneForm(title: "Audio Output") {
            Section {
                Picker("Output device", selection: Binding(get: { device }, set: { device = $0; player.outputChanged() })) {
                    Text("System default").tag("")
                    ForEach(devices) { d in Text(d.name).tag(d.name) }
                    if !device.isEmpty, !devices.contains(where: { $0.name == device }) { Text("\(device) (not connected)").tag(device) }
                }
                Toggle("Switch the device to the sample rate of the file", isOn: Binding(get: { match }, set: { match = $0; player.outputChanged() }))
                Toggle("Exclusive access (no other app can use the device)", isOn: Binding(get: { exclusive }, set: { exclusive = $0; player.outputChanged() }))
            }
            Section("Now") {
                LabeledContent("Device", value: player.engine.deviceName.isEmpty ? "—" : player.engine.deviceName)
                LabeledContent("Device sample rate", value: player.engine.deviceRate > 0 ? rateString(player.engine.deviceRate) : "—")
                LabeledContent("File sample rate", value: player.currentMeta?.sampleRate.map { rateString($0) } ?? "—")
                if let r = player.currentMeta?.sampleRate, player.engine.deviceRate > 0, abs(r - player.engine.deviceRate) > 0.5 {
                    Text("The device runs at another rate than the file, so macOS resamples. Turn on the switch above, or pick a device that supports \(rateString(r)).")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            .id(tick)
            Section {
                Text("Bit-perfect playback needs: matching sample rate, volume at maximum, speed 100%, pitch 0, equalizer off, normalization off, monitor on Stereo.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { devices = AudioDevices.outputs() }
        .onReceive(timer) { _ in devices = AudioDevices.outputs(); tick += 1 }
    }
}

// MARK: Equalizer

private struct EqualizerPane: View {
    @EnvironmentObject var player: PlayerController
    @AppStorage(K.eqEnabled) private var enabled = false
    @AppStorage(K.eqPreamp) private var preamp = 0.0
    @AppStorage(K.eqPreset) private var preset = "Flat"
    @LocalState private var gains: [Float] = EQ.storedGains()

    var body: some View {
        PaneForm(title: "Equalizer") {
            Section {
                Toggle("Equalizer", isOn: Binding(get: { enabled }, set: { enabled = $0; player.engine.applyEQ() }))
                Picker("Preset", selection: Binding(get: { preset }, set: { choose($0) })) {
                    ForEach(EQ.presets.map { $0.0 }, id: \.self) { Text($0).tag($0) }
                    if preset == "Custom" { Text("Custom").tag("Custom") }
                }
            }
            Section {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(0..<10, id: \.self) { i in
                        VStack(spacing: 6) {
                            Text(String(format: "%+.0f", gains[i])).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                            VSlider(value: Binding(get: { Double(gains[i]) }, set: { setGain(i, Float($0)) }), range: -12...12)
                                .frame(width: 30, height: 150)
                            Text(EQ.labels[i]).font(.system(size: 10.5, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 6)
                .opacity(enabled ? 1 : 0.5)
                LabeledContent("Preamp") {
                    HStack {
                        Text(String(format: "%+.1f dB", preamp)).monospacedDigit().foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
                        Slider(value: Binding(get: { preamp }, set: { preamp = $0; player.engine.applyEQ() }), in: -12...12).frame(width: 190)
                    }
                }
                HStack {
                    Spacer()
                    Button("Reset") { choose("Flat"); preamp = 0; player.engine.applyEQ() }
                }
            }
            Section {
                Text("Ten bands, one octave wide each, ±12 dB. The equalizer works on audio files; the sound of videos is played unchanged.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func store() {
        UserDefaults.standard.set(gains.map { NSNumber(value: $0) }, forKey: K.eqGains)
        player.engine.applyEQ()
    }
    private func setGain(_ i: Int, _ v: Float) {
        gains[i] = (v * 2).rounded() / 2
        preset = "Custom"
        store()
    }
    private func choose(_ name: String) {
        preset = name
        if let p = EQ.presets.first(where: { $0.0 == name }) { gains = p.1; store() }
    }
}

/// Vertical slider (a rotated system slider keeps tracking the mouse sideways).
private struct VSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            let f = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.primary.opacity(0.15)).frame(width: 4)
                Capsule().fill(.tint).frame(width: 4, height: max(4, h * f))
                Circle().fill(Color.white).frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
                    .offset(y: -(h - 14) * f)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                let k = 1 - Double(max(0, min(h, d.location.y)) / max(1, h))
                value = range.lowerBound + k * (range.upperBound - range.lowerBound)
            })
        }
    }
}

// MARK: Waveform

private struct WaveformPane: View {
    @EnvironmentObject var player: PlayerController
    @AppStorage(K.waveColor) private var waveColor = WaveColor.blue
    @AppStorage(K.colorPerTrack) private var perTrack = false
    @AppStorage(K.stereoSplit) private var stereoSplit = false
    @AppStorage(K.showClipping) private var showClipping = true
    @AppStorage(K.showMarkers) private var showMarkers = true
    @AppStorage(K.cacheFolder) private var cacheFolder = ""

    var body: some View {
        PaneForm(title: "Waveform") {
            Section("Colour") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 7), spacing: 10) {
                    ForEach(0..<WaveColor.count, id: \.self) { i in
                        VStack(spacing: 3) {
                            Circle().fill(WaveColor.color(i)).frame(width: 26, height: 26)
                                .overlay(Circle().strokeBorder(Color.primary, lineWidth: waveColor == i ? 2 : 0).padding(-3))
                            Text(WaveColor.names[i]).font(.system(size: 9.5)).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { waveColor = i }
                    }
                }
                .padding(.vertical, 4)
                Toggle("Give every track its own colour", isOn: $perTrack)
            }
            Section("Display") {
                Toggle("Show left and right separately", isOn: $stereoSplit)
                Toggle("Mark clipped places in red", isOn: $showClipping)
                Toggle("Show markers", isOn: $showMarkers)
                Text("Click or drag to seek, Shift-drag to set a loop, scroll or pinch to zoom, double-click to show the whole file.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Cache") {
                LabeledContent("Folder for decoded audio") {
                    HStack {
                        Text(cacheFolder.isEmpty ? "Default (system cache)" : cacheFolder).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…") { if let f = chooseFolder() { cacheFolder = f } }
                        if !cacheFolder.isEmpty { Button("Default") { cacheFolder = "" } }
                    }
                }
                LabeledContent("Left-over cache files") { Button("Clear") { Storage.clearCache() } }
                Text("A playing file is unpacked here (about 20 MB per minute at 48 kHz) and removed when it closes. Choose a folder on another disk if the system disk is short of space.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Video

private struct VideoPane: View {
    @AppStorage(K.subtitlesOn) private var subtitlesOn = false
    @AppStorage(K.subtitleLanguage) private var subtitleLanguage = ""
    @AppStorage(K.snapshotFolder) private var snapshotFolder = ""
    @AppStorage(K.snapshotFormat) private var snapshotFormat = "png"
    @AppStorage(K.ffmpegPath) private var ffmpegPath = ""

    var body: some View {
        PaneForm(title: "Video & Subtitles") {
            Section("Subtitles") {
                Toggle("Turn subtitles on when a video has them", isOn: $subtitlesOn)
                TextField("Preferred language (for example: en, ru, uz)", text: $subtitleLanguage)
                Text("Subtitles that are inside the video file are shown. Separate .srt files are not read yet.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Snapshots") {
                Picker("Format", selection: $snapshotFormat) { Text("PNG").tag("png"); Text("JPEG").tag("jpg") }
                LabeledContent("Folder") {
                    HStack {
                        Text(snapshotFolder.isEmpty ? "Pictures" : snapshotFolder).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…") { if let f = chooseFolder() { snapshotFolder = f } }
                        if !snapshotFolder.isEmpty { Button("Default") { snapshotFolder = "" } }
                    }
                }
            }
            Section("ffmpeg") {
                LabeledContent("Status") {
                    Text(FFmpeg.ffmpeg ?? "Not found").foregroundStyle(FFmpeg.available ? Color.secondary : Color.orange).lineLimit(1).truncationMode(.middle)
                }
                LabeledContent("Custom location") {
                    HStack {
                        Text(ffmpegPath.isEmpty ? "Automatic" : ffmpegPath).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose Folder…") { if let f = chooseFolder() { ffmpegPath = f } }
                        if !ffmpegPath.isEmpty { Button("Automatic") { ffmpegPath = "" } }
                    }
                }
                Text("ffmpeg comes inside the app. It reads the audio formats macOS does not (OGG, Opus, WMA, APE ...) and does the converting and tag writing. Videos other than MP4 and MOV are played by the built-in mpv.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Library

private struct LibraryPane: View {
    @EnvironmentObject var player: PlayerController
    @AppStorage(K.includeSubfolders) private var subfolders = true
    @AppStorage(K.addAudio) private var addAudio = true
    @AppStorage(K.addVideo) private var addVideo = true

    var body: some View {
        PaneForm(title: "Library & Files") {
            Section("Watched folders") {
                let watched = player.playlists.filter { $0.watchedFolder != nil }
                if watched.isEmpty { Text("No folder is watched.").foregroundStyle(.secondary) }
                ForEach(watched) { pl in
                    LabeledContent(pl.name) {
                        HStack {
                            Text(pl.watchedFolder ?? "").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                            Button("Rescan") { player.rescan(pl.id) }
                            Button("Stop") { player.setWatchedFolder(pl.id, nil) }
                        }
                    }
                }
                Button("Watch a Folder…") {
                    if let f = chooseFolder() { player.newPlaylist((f as NSString).lastPathComponent, watching: f) }
                }
                Text("A watched folder gets its own playlist; new files that appear in the folder are added to it.").font(.caption).foregroundStyle(.secondary)
            }
            Section("When folders are added") {
                Toggle("Include sub-folders", isOn: $subfolders)
                Toggle("Add audio files", isOn: $addAudio)
                Toggle("Add video files", isOn: $addVideo)
            }
            Section("Playlists") {
                LabeledContent("Playlists", value: "\(player.playlists.count)")
                LabeledContent("Tracks", value: "\(player.playlists.reduce(0) { $0 + $1.tracks.count })")
            }
        }
    }
}

// MARK: Shortcuts

private struct ShortcutsPane: View {
    @EnvironmentObject var store: ShortcutStore

    var body: some View {
        PaneForm(title: "Shortcuts") {
            Section {
                ForEach(PlayerAction.allCases) { a in
                    LabeledContent(a.title) {
                        HStack(spacing: 6) {
                            Button {
                                store.recording = store.recording == a ? nil : a
                            } label: {
                                Text(store.recording == a ? "Press a key…" : (store.map[a.rawValue]?.display ?? "None"))
                                    .frame(minWidth: 90)
                            }
                            Button { store.set(nil, for: a) } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).foregroundStyle(.secondary).disabled(store.map[a.rawValue] == nil)
                        }
                    }
                }
            }
            Section {
                HStack {
                    Text("Click a shortcut, then press the new key. Esc cancels. The media keys of the keyboard always work.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset All") { store.reset() }
                }
            }
        }
        .onDisappear { store.recording = nil }
    }
}

// MARK: Appearance

private struct AppearancePane: View {
    @AppStorage(K.theme) private var theme = 2
    @AppStorage(K.glass) private var glass = 1
    @AppStorage(K.accentFollowsWave) private var accentFollows = true

    var body: some View {
        PaneForm(title: "Appearance") {
            Section {
                Picker("Theme", selection: $theme) { Text("Same as macOS").tag(2); Text("Light").tag(1); Text("Dark").tag(0) }
                Picker("Glass", selection: $glass) { Text("Clear").tag(0); Text("Medium").tag(1); Text("Frosted").tag(2) }
                Toggle("Buttons and highlights take the waveform colour", isOn: $accentFollows)
            }
        }
    }
}

// MARK: Mini player

private struct MiniPane: View {
    @AppStorage(K.miniOnTop) private var onTop = true
    @AppStorage(K.miniOpacity) private var opacity = 1.0
    @AppStorage(K.miniWave) private var wave = true

    var body: some View {
        PaneForm(title: "Mini Player") {
            Section {
                Toggle("Keep the mini player above other windows", isOn: $onTop)
                Toggle("Show the waveform", isOn: $wave)
                LabeledContent("Opacity") {
                    HStack {
                        Text(String(format: "%.0f%%", opacity * 100)).monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                        Slider(value: $opacity, in: 0.4...1).frame(width: 170)
                    }
                }
                LabeledContent("Mini player") { Button("Show / Hide") { MiniPanelController.shared.toggle() } }
                Text("Drag it anywhere. Double-click the cover to come back to the main window.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Updates

private struct UpdatesPane: View {
    @ObservedObject private var updater = Updater.shared
    @AppStorage(K.autoCheckUpdates) private var auto = true

    var body: some View {
        PaneForm(title: "Updates") {
            Section {
                LabeledContent("This version", value: appVersion)
                Toggle("Check for a new version once a day", isOn: $auto)
                LabeledContent("GitHub releases") {
                    HStack {
                        if updater.busy { ProgressView().controlSize(.small) }
                        Button("Check Now") { updater.check(manual: true) }.disabled(updater.busy)
                    }
                }
                if !updater.status.isEmpty { Text(updater.status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                if updater.latest != nil {
                    Button(updater.downloadURL != nil ? "Download the New Version" : "Open the Release Page") { updater.download() }.disabled(updater.busy)
                }
            }
            Section {
                Text("A new version is downloaded to the Downloads folder as a zip. Replacing the app is done by hand: quit Max Player, unzip, move the new app over the old one.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
