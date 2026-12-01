import SwiftUI
import AppKit
import AVFoundation
import MediaPlayer
import UniformTypeIdentifiers
import MaxCore

/// Values that change many times a second. Only the small views that show them observe this object.
final class PlaybackClock: ObservableObject {
    @Published var position: Double = 0
    @Published var peakL: Float = 0
    @Published var peakR: Float = 0
    @Published var peaksVersion = 0
    @Published var decoded: Double = 0
}

final class PlayerController: ObservableObject {
    static let shared = PlayerController()

    // library
    @Published var playlists: [Playlist] = []
    @Published var selectedPlaylist: UUID?
    @Published var meta: [String: TrackMeta] = [:]
    @Published var selection: Set<UUID> = []
    @Published var search = ""
    // now playing
    @Published var current: Track?
    @Published var playingPlaylist: UUID?
    @Published var isPlaying = false
    @Published var duration: Double = 0
    @Published var loading = false
    @Published var artwork: NSImage?
    @Published var message: String?
    @Published var isVideo = false
    @Published var videoReady = false
    @Published var videoPrep: Double?
    @Published var videoUsesMpv = false
    @Published var decoding = false
    // transport
    @Published var volume: Double = 1
    @Published var shuffle = false
    @Published var repeatMode = 0
    @Published var speed: Double = 1
    @Published var semitones: Double = 0
    @Published var monitor = 0
    // loop
    @Published var loopOn = false
    @Published var loopA: Double?
    @Published var loopB: Double?
    // A/B
    @Published var bTrack: Track?
    @Published var bActive = false
    @Published var gainMatch = true
    // sleep
    @Published var sleepUntil: Date?
    @Published var stopAfterCurrent = false
    @Published var prefsVersion = 0

    let clock = PlaybackClock()
    let engine = AudioEngine()
    let video = VideoEngine()
    private(set) var audio: AudioData?
    private var job: DecodeJob?
    private var decodeDone = true
    private var loadToken = 0
    // gapless
    private var nextTrack: Track?
    private var nextAudio: AudioData?
    private var nextJob: DecodeJob?
    private var nextInSlot = false
    private var nextDone = false
    private var nextToken = 0
    // B
    private var bAudio: AudioData?
    private var bJob: DecodeJob?
    private var bDone = false
    private var bToken = 0
    private var bLufs: Double?

    private var timer: Timer?
    private var tickCount = 0
    private var saveItem: DispatchWorkItem?
    private var failures = 0
    private var analysisTask: Task<Void, Never>?
    private var analysisFailed: Set<String> = []
    private var stampCache: [String: String] = [:]
    private var watchers: [UUID: FolderWatcher] = [:]
    private var prefsPending = false
    private var remuxProcess: Process?
    private var pendingEvent: Int32 = 0
    private var abSettle = 0

    // MARK: - Start

    init() {
        K.registerDefaults()
        volume = prefs.double(forKey: K.volume)
        shuffle = prefs.bool(forKey: K.shuffle)
        repeatMode = prefs.integer(forKey: K.repeatMode)
        meta = Storage.load([String: TrackMeta].self, "meta.json") ?? [:]
        var restored: LibraryState?
        if prefs.bool(forKey: K.restoreSession) { restored = Storage.load(LibraryState.self, "library.json") }
        let state = restored ?? LibraryState()
        playlists = state.playlists.isEmpty ? [Playlist(name: "Playlist")] : state.playlists
        selectedPlaylist = state.selected ?? playlists.first?.id
        if playlists.first(where: { $0.id == selectedPlaylist }) == nil { selectedPlaylist = playlists.first?.id }

        mc_player_set_volume(engine.player, Float(volume * volume))
        mc_player_set_crossfade(engine.player, prefs.double(forKey: K.crossfade))
        engine.onError = { [weak self] m in DispatchQueue.main.async { self?.message = m } }
        video.onEnded = { [weak self] in self?.trackEnded() }
        video.setVolume(Float(volume * volume))

        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        setupRemoteCommands()
        _ = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.prefsChanged()
        }
        // last session: show the track that was playing, paused at its start
        if let pid = state.playingPlaylist, let tid = state.playingTrack,
           let pl = playlists.first(where: { $0.id == pid }), let tr = pl.tracks.first(where: { $0.id == tid }),
           FileManager.default.fileExists(atPath: tr.path) {
            DispatchQueue.main.async { [weak self] in self?.play(tr, in: pid, autoplay: false) }
        }
        DispatchQueue.main.async { [weak self] in
            self?.syncWatchers()
            self?.scheduleAnalysis()
        }
    }

    private func prefsChanged() {
        // many defaults change together (sliders); one refresh per run loop turn is enough
        guard !prefsPending else { return }
        prefsPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.prefsPending = false
            self.prefsVersion += 1
            mc_player_set_crossfade(self.engine.player, prefs.double(forKey: K.crossfade))
        }
    }

    // MARK: - Lookups

    var playlistIndex: Int? { playlists.firstIndex { $0.id == selectedPlaylist } }
    var visibleTracks: [Track] {
        guard let i = playlistIndex else { return [] }
        let all = playlists[i].tracks
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { t in
            let m = meta[t.path]
            if t.fileName.lowercased().contains(q) { return true }
            if (m?.title ?? "").lowercased().contains(q) || (m?.artist ?? "").lowercased().contains(q) { return true }
            return false
        }
    }
    func title(_ t: Track) -> String {
        if let s = meta[t.path]?.title, !s.isEmpty { return s }
        return t.fileName
    }
    func artist(_ t: Track) -> String { meta[t.path]?.artist ?? "" }
    func updateMeta(_ path: String, _ change: (inout TrackMeta) -> Void) {
        var m = meta[path] ?? TrackMeta()
        change(&m)
        meta[path] = m
        saveSoon()
    }
    func colorIndex(for t: Track) -> Int {
        if let c = meta[t.path]?.color { return c }
        if prefs.bool(forKey: K.colorPerTrack) {
            var h = 0
            for u in t.path.unicodeScalars { h = (h &* 31 &+ Int(u.value)) & 0xffff }
            return h % WaveColor.count
        }
        return prefs.integer(forKey: K.waveColor)
    }
    var waveColorIndex: Int {
        if let c = current { return colorIndex(for: c) }
        return prefs.integer(forKey: K.waveColor)
    }
    var accent: Color { prefs.bool(forKey: K.accentFollowsWave) ? WaveColor.color(waveColorIndex) : Color.accentColor }
    var accentNS: NSColor { prefs.bool(forKey: K.accentFollowsWave) ? WaveColor.ns(waveColorIndex) : NSColor.controlAccentColor }
    /// the waveform always wears the chosen colour, whatever the accent setting
    var waveNS: NSColor { WaveColor.ns(waveColorIndex) }
    var currentMeta: TrackMeta? { current.flatMap { meta[$0.path] } }
    var markers: [Marker] { (currentMeta?.markers ?? []).sorted { $0.time < $1.time } }
    var formatLine: String {
        guard let c = current else { return "" }
        let m = meta[c.path]
        var parts: [String] = [c.ext]
        if let codec = m?.codec, !codec.isEmpty, codec != c.ext, codec != "PCM" { parts.append(codec) }
        if let b = m?.bits, b > 0 { parts.append("\(b)-bit") }
        if let r = m?.sampleRate, r > 0 { parts.append(rateString(r)) }
        if let ch = m?.channels { parts.append(ch == 1 ? "Mono" : ch == 2 ? "Stereo" : "\(ch) ch") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Library

    func openPanel() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.prompt = "Open"
        guard p.runModal() == .OK else { return }
        open(urls: p.urls)
    }

    /// Files opened from Finder or the Open panel. By default they take the place of what was in the playlist
    /// (Settings > Playback > "Opened files"); dropping files onto the window always adds.
    func open(urls: [URL]) {
        let files = mediaFiles(in: urls, recursive: prefs.bool(forKey: K.includeSubfolders),
                               audio: prefs.bool(forKey: K.addAudio), video: prefs.bool(forKey: K.addVideo))
        guard !files.isEmpty else { return }
        if prefs.integer(forKey: K.openIn) == 0, let i = playlistIndex, playlists[i].watchedFolder == nil {
            playlists[i].tracks.removeAll()
            selection.removeAll()
            invalidateNext()
        }
        add(urls: urls, play: true)
    }

    func add(urls: [URL], to playlist: UUID? = nil, play: Bool) {
        let files = mediaFiles(in: urls, recursive: prefs.bool(forKey: K.includeSubfolders),
                               audio: prefs.bool(forKey: K.addAudio), video: prefs.bool(forKey: K.addVideo))
        guard !files.isEmpty else { return }
        var pid = playlist ?? selectedPlaylist
        if playlist == nil, prefs.integer(forKey: K.openIn) == 1 || playlists.isEmpty {
            var name = "Playlist"
            if let f = urls.first {
                var isDir: ObjCBool = false
                _ = FileManager.default.fileExists(atPath: f.path, isDirectory: &isDir)
                name = isDir.boolValue ? f.lastPathComponent : f.deletingLastPathComponent().lastPathComponent
            }
            let pl = Playlist(name: name)
            playlists.append(pl)
            pid = pl.id
            selectedPlaylist = pl.id
        }
        guard let target = pid, let i = playlists.firstIndex(where: { $0.id == target }) else { return }
        var have = Set(playlists[i].tracks.map(\.path))
        var first: Track?
        var added: [Track] = []
        for f in files {
            if have.contains(f.path) {
                if first == nil { first = playlists[i].tracks.first { $0.path == f.path } }
                continue
            }
            let t = Track(path: f.path)
            have.insert(f.path)
            added.append(t)
            if first == nil { first = t }
        }
        playlists[i].tracks.append(contentsOf: added)
        saveSoon()
        readTags(added)
        if play, let first { self.play(first, in: target) } else { invalidateNext(); prepareNext() }
        scheduleAnalysis()
    }

    private func readTags(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        Task { @MainActor [weak self] in
            for t in tracks {
                let info = await Tags.read(t.url)
                guard let self else { return }
                self.updateMeta(t.path) { m in
                    m.title = info.title ?? m.title
                    m.artist = info.artist ?? m.artist
                    m.album = info.album ?? m.album
                    if m.duration == nil { m.duration = info.duration }
                }
            }
        }
    }

    @discardableResult
    func newPlaylist(_ name: String = "New Playlist", watching folder: String? = nil) -> UUID {
        var pl = Playlist(name: name)
        pl.watchedFolder = folder
        playlists.append(pl)
        selectedPlaylist = pl.id
        saveSoon()
        if folder != nil { syncWatchers(); rescan(pl.id) }
        return pl.id
    }
    func renamePlaylist(_ id: UUID, _ name: String) {
        guard let i = playlists.firstIndex(where: { $0.id == id }), !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        playlists[i].name = name
        saveSoon()
    }
    func deletePlaylist(_ id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists.remove(at: i)
        if playlists.isEmpty { playlists = [Playlist(name: "Playlist")] }
        if selectedPlaylist == id { selectedPlaylist = playlists[min(i, playlists.count - 1)].id }
        syncWatchers()
        invalidateNext(); prepareNext()
        saveSoon()
    }
    func remove(_ ids: Set<UUID>) {
        guard let i = playlistIndex, !ids.isEmpty else { return }
        playlists[i].tracks.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        invalidateNext(); prepareNext()
        saveSoon()
    }
    func move(from source: IndexSet, to destination: Int) {
        guard let i = playlistIndex, search.isEmpty else { return }
        playlists[i].tracks.move(fromOffsets: source, toOffset: destination)
        invalidateNext(); prepareNext()
        saveSoon()
    }
    func clearPlaylist() {
        guard let i = playlistIndex else { return }
        playlists[i].tracks.removeAll()
        selection.removeAll()
        invalidateNext()
        saveSoon()
    }
    func reveal(_ t: Track) { NSWorkspace.shared.activateFileViewerSelecting([t.url]) }
    func setColor(_ index: Int?, for tracks: [Track]) {
        for t in tracks { updateMeta(t.path) { $0.color = index } }
        objectWillChange.send()
    }

    // watched folders
    func syncWatchers() {
        let wanted = Dictionary(uniqueKeysWithValues: playlists.compactMap { p in p.watchedFolder.map { (p.id, $0) } })
        for (id, w) in watchers where wanted[id] != w.path { w.stop(); watchers[id] = nil }
        for (id, path) in wanted where watchers[id] == nil {
            watchers[id] = FolderWatcher(path: path) { [weak self] in self?.rescan(id) }
            rescan(id)
        }
    }
    func rescan(_ id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }), let folder = playlists[i].watchedFolder else { return }
        let files = mediaFiles(in: [URL(fileURLWithPath: folder)], recursive: prefs.bool(forKey: K.includeSubfolders),
                               audio: prefs.bool(forKey: K.addAudio), video: prefs.bool(forKey: K.addVideo))
        let have = Set(playlists[i].tracks.map(\.path))
        let fresh = files.filter { !have.contains($0.path) }.map { Track(path: $0.path) }
        guard !fresh.isEmpty else { return }
        playlists[i].tracks.append(contentsOf: fresh)
        readTags(fresh)
        saveSoon()
        scheduleAnalysis()
    }
    func setWatchedFolder(_ id: UUID, _ path: String?) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].watchedFolder = path
        syncWatchers()
        saveSoon()
    }

    // MARK: - Persistence

    func saveSoon() {
        saveItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: item)
    }
    func saveNow() {
        saveItem?.cancel()
        savePosition()
        Storage.save(meta, "meta.json")
        Storage.save(LibraryState(playlists: playlists, selected: selectedPlaylist, playingPlaylist: playingPlaylist, playingTrack: current?.id), "library.json")
        prefs.set(volume, forKey: K.volume)
        prefs.set(shuffle, forKey: K.shuffle)
        prefs.set(repeatMode, forKey: K.repeatMode)
    }
    private func savePosition() {
        guard prefs.bool(forKey: K.rememberPosition), let c = current, duration > 0 else { return }
        let pos = clock.position
        var m = meta[c.path] ?? TrackMeta()
        m.lastPosition = pos > duration - 5 ? 0 : pos
        meta[c.path] = m
    }

    // MARK: - Loading and playing

    private func gain(for t: Track) -> Float {
        let target = prefs.integer(forKey: K.normalization)
        guard target != 0, let lufs = meta[t.path]?.lufs, lufs > -70 else { return 1 }
        var db = Double(target) - lufs
        if prefs.bool(forKey: K.preventClipping), let tp = meta[t.path]?.truePeak { db = min(db, -1.0 - tp) }
        return Float(pow(10.0, max(-30, min(20, db)) / 20.0))
    }

    /// tracks played before the current one (so "Previous" goes back along the real path, also while shuffling)
    private var history: [UUID] = []
    private var goingBack = false

    func play(_ track: Track, in playlist: UUID? = nil, at start: Double? = nil, autoplay: Bool = true) {
        savePosition()
        if !goingBack, let c = current, c.id != track.id {
            history.append(c.id)
            if history.count > 200 { history.removeFirst(history.count - 200) }
        }
        goingBack = false
        invalidateNext()            // first: it may still have to adopt a hand-over the render already made
        loadToken += 1
        let token = loadToken
        job?.cancel(); job = nil
        clearB()
        remuxProcess?.terminate(); remuxProcess = nil
        mc_player_play(engine.player, 0)
        mc_player_set_track(engine.player, Slot.a, nil, 0, 0, 2, 48000, 1)
        // nothing of the old track may reach the new one (two kinds of event can be waiting)
        _ = mc_player_take_event(engine.player); _ = mc_player_take_event(engine.player); pendingEvent = CoreEvent.none
        video.unload()
        audio = nil
        current = track
        if let playlist { playingPlaylist = playlist } else if playingPlaylist == nil { playingPlaylist = selectedPlaylist }
        loading = true
        isPlaying = false
        isVideo = MediaKind.isVideo(track.url)
        videoReady = false
        videoPrep = nil
        decodeDone = true
        decoding = false
        duration = meta[track.path]?.duration ?? 0
        clock.position = 0
        clock.decoded = 0
        clock.peaksVersion += 1
        loopOn = false
        if prefs.bool(forKey: K.rememberLoops) { loopA = meta[track.path]?.loopA; loopB = meta[track.path]?.loopB } else { loopA = nil; loopB = nil }
        mc_player_set_loop(engine.player, 0, 0, 0)
        artwork = nil
        videoUsesMpv = false
        // MKV, WebM, AVI ...: the built-in mpv plays them directly (no decoding pass, no conversion)
        if isVideo, !MediaKind.nativeVideo.contains(track.url.pathExtension.lowercased()) {
            startMpvVideo(track, start: start, autoplay: autoplay, token: token)
            return
        }
        loadArtwork(track, token)
        Task { @MainActor [weak self] in
            do {
                let (data, job) = try await Decoder.open(track.url)
                guard let self, token == self.loadToken else { job.cancel(); return }
                self.failures = 0
                self.startLoaded(track, data, job, start: start, autoplay: autoplay, token: token)
            } catch {
                guard let self, token == self.loadToken else { return }
                self.loading = false
                self.message = "\(track.fileName): \(error.localizedDescription)"
                self.failures += 1
                if autoplay, self.failures < 4, let n = self.pickNext(wrap: false) { self.play(n) }
            }
        }
    }

    private func startMpvVideo(_ track: Track, start: Double?, autoplay: Bool, token: Int) {
        videoUsesMpv = true
        var startPos = start ?? 0
        if start == nil, prefs.bool(forKey: K.rememberPosition), let last = meta[track.path]?.lastPosition, last > 1 { startPos = last }
        updateMeta(track.path) { $0.hasVideo = true }
        video.loadMpv(track.url, start: startPos, autoplay: autoplay, keepPitch: prefs.bool(forKey: K.keepPitch)) { [weak self] ok in
            guard let self, token == self.loadToken else { return }
            self.loading = false
            guard ok else {
                self.message = "\(track.fileName): this video could not be opened."
                self.failures += 1
                if autoplay, self.failures < 4, let n = self.pickNext(wrap: false) { self.play(n) }
                return
            }
            self.failures = 0
            self.video.setVolume(Float(self.volume * self.volume))
            self.videoReady = true
            self.duration = self.video.duration
            if self.duration > 0 { self.updateMeta(track.path) { $0.duration = self.duration } }
            if startPos > 0 { self.clock.position = startPos }
            if !prefs.bool(forKey: K.subtitlesOn) { self.video.mpv.selectSubtitle(nil) }
            if autoplay { self.video.play(rate: self.speed); self.isPlaying = true }
            self.updateNowPlaying()
        }
    }

    private func loadArtwork(_ track: Track, _ token: Int) {
        Task { @MainActor [weak self] in
            let d = await Tags.artwork(track.url)
            guard let self, token == self.loadToken else { return }
            self.artwork = d.flatMap { NSImage(data: $0) }?.resized(max: 600)
            self.updateNowPlaying()
        }
    }

    private func startLoaded(_ track: Track, _ data: AudioData, _ job: DecodeJob, start: Double?, autoplay: Bool, token: Int) {
        audio = data
        self.job = job
        decodeDone = false
        decoding = true
        loading = false
        isVideo = data.hasVideo
        duration = data.duration
        updateMeta(track.path) { m in
            m.sampleRate = data.sampleRate
            m.channels = data.sourceChannels
            m.bits = data.bits > 0 ? data.bits : nil
            m.codec = data.codec
            m.hasVideo = data.hasVideo
        }
        var startPos = start ?? 0
        if start == nil, prefs.bool(forKey: K.rememberPosition), let last = meta[track.path]?.lastPosition, last > 1, last < duration - 5 { startPos = last }
        engine.setSpeed(speed, semitones: semitones, keepPitch: prefs.bool(forKey: K.keepPitch))
        if isVideo {
            // the picture and its sound come from the video engine: no need to decode the whole audio track
            job.cancel()
            decodeDone = true
            decoding = false
            prepareVideo(track, data, start: startPos, autoplay: autoplay, token: token)
        } else {
            engine.configure(rate: data.sampleRate)
            mc_player_set_track(engine.player, Slot.a, data.ptr, Int64(data.capacityFrames), Int64(data.frames), 2, data.sampleRate, gain(for: track))
            mc_player_set_monitor(engine.player, Int32(monitor))
            if startPos > 0 { mc_player_seek(engine.player, startPos); clock.position = startPos }
            if autoplay { mc_player_play(engine.player, 1); isPlaying = true }
        }
        updateNowPlaying()
    }

    private func prepareVideo(_ track: Track, _ data: AudioData, start: Double, autoplay: Bool, token: Int) {
        let begin: (URL, Bool) -> Void = { [weak self] url, temp in
            guard let self, token == self.loadToken else { if temp { try? FileManager.default.removeItem(at: url) }; return }
            self.video.load(url, temporary: temp, keepPitch: prefs.bool(forKey: K.keepPitch))
            self.video.setVolume(Float(self.volume * self.volume))
            if start > 0 { self.video.seek(start); self.clock.position = start }
            self.videoReady = true
            self.videoPrep = nil
            if prefs.bool(forKey: K.subtitlesOn) { self.selectDefaultSubtitle() }
            if autoplay { self.video.play(rate: self.speed); self.isPlaying = true }
            self.updateNowPlaying()
        }
        if !data.needsRemux { begin(track.url, false); return }
        guard let tool = FFmpeg.ffmpeg else { message = DecodeError.needsFFmpeg.localizedDescription; return }
        let out = Storage.cacheFolder.appendingPathComponent(UUID().uuidString + ".mp4")
        let total = max(1, data.estimatedDuration)
        let args = FFmpegJobs.remuxArgs(input: track.path, output: out.path, videoCodec: data.videoCodec ?? "", audioCodec: data.codec, pixFmt: data.videoPixFmt ?? "")
        videoPrep = 0
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = FFmpeg.run(tool, args, onErrLine: { line in
                if let s = FFmpeg.progressSeconds(line) { DispatchQueue.main.async { if let self, token == self.loadToken { self.videoPrep = min(1, s / total) } } }
            }, register: { p in DispatchQueue.main.async { if let self, token == self.loadToken { self.remuxProcess = p } else { p.terminate() } } })
            DispatchQueue.main.async {
                guard let self else { return }
                if token == self.loadToken { self.remuxProcess = nil }
                if r.status == 0 { begin(out, true) }
                else {
                    try? FileManager.default.removeItem(at: out)
                    if token == self.loadToken { self.videoPrep = nil; self.message = "This video could not be prepared for playback." }
                }
            }
        }
    }

    private func selectDefaultSubtitle() {
        let lang = prefs.string(forKey: K.subtitleLanguage) ?? ""
        Task { @MainActor [weak self] in
            guard let self else { return }
            let opts = await self.video.options(.legible)
            let pick = opts.first { !lang.isEmpty && ($0.extendedLanguageTag ?? "").hasPrefix(lang) } ?? opts.first
            if let pick { await self.video.select(pick, .legible) }
        }
    }

    // MARK: - Tick (30 times a second)

    private func tick() {
        tickCount += 1
        let p = engine.player
        if isVideo {
            if videoReady {
                let pos = video.position
                if abs(pos - clock.position) > 0.005 { clock.position = pos }
                let d = video.duration
                if d > 0, abs(d - duration) > 0.05 { duration = d }
                if loopOn, let a = loopA, let b = loopB, b > a, isPlaying, pos >= b { video.seek(a) }
                video.pollEnded()
            }
            _ = mc_player_take_event(p)
        } else {
            var ev = pendingEvent
            pendingEvent = CoreEvent.none
            if ev == CoreEvent.none { ev = mc_player_take_event(p) }
            if audio != nil {
                let pos = mc_player_position(p)
                if pos != clock.position { clock.position = pos }
                var l: Float = 0, r: Float = 0
                mc_player_meters(p, &l, &r)
                let nl = max(l, clock.peakL * 0.86), nr = max(r, clock.peakR * 0.86)
                if abs(nl - clock.peakL) > 0.0005 { clock.peakL = nl < 0.0005 ? 0 : nl }
                if abs(nr - clock.peakR) > 0.0005 { clock.peakR = nr < 0.0005 ? 0 : nr }
            }
            if ev == CoreEvent.advanced { advancedToNext() } else if ev == CoreEvent.ended { trackEnded() }
        }
        if let data = audio, !decodeDone {
            let done = data.finished        // read before the frame count: the last buffer must be included
            let f = data.frames
            if !isVideo { mc_player_set_available(p, Slot.a, Int64(f), done ? Int64(max(f, 1)) : 0) }
            let dec = Double(f) / data.sampleRate
            if dec != clock.decoded { clock.decoded = dec }
            if tickCount % 4 == 0 || done { clock.peaksVersion += 1 }
            if done {
                decodeDone = true
                decoding = false
                if !isVideo { duration = data.duration }
                if f == 0, let e = data.failure { message = e }
                else if f > 0, let c = current { finishAnalysis(c.path, data); prepareNext() }
            }
        }
        if bAudio != nil {
            // the core leaves B by itself when B runs out (and refuses B past its end): show what really plays
            if abSettle > 0 { abSettle -= 1 }
            else {
                let onB = mc_player_active(p) == Slot.b
                if onB != bActive { bActive = onB }
            }
        }
        if let b = bAudio, !bDone {
            let done = b.finished
            mc_player_set_available(p, Slot.b, Int64(b.frames), done ? Int64(max(b.frames, 1)) : 0)
            if done { bDone = true; bLufs = b.loudness().integratedLUFS; applyGainMatch() }
        }
        if let n = nextAudio, !nextDone {
            let done = n.finished
            if nextInSlot { mc_player_set_available(p, Slot.next, Int64(n.frames), done ? Int64(max(n.frames, 1)) : 0) }
            if done { nextDone = true }
        }
        if let until = sleepUntil, Date() >= until { sleepUntil = nil; pause() }
        if tickCount % 300 == 0, isPlaying { savePosition() }
    }

    // MARK: - Analysis

    private static func analyse(_ data: AudioData) async -> (mc_loudness, [Double], [Int8], Double, Int) {
        await Task.detached(priority: .utility) {
            let l = data.loudness()
            let clips = data.clipRegions()
            let ov = data.overview()
            // tempo and key are not shown in the app (the user does not need them), so they are not computed either;
            // the detectors stay in MaxCore
            return (l, clips, ov, 0.0, -1)
        }.value
    }

    private func finishAnalysis(_ path: String, _ data: AudioData) {
        let stamp = fileStamp(path)
        stampCache[path] = stamp
        if let m = meta[path], m.analyzed, m.stamp == stamp {
            updateMeta(path) { $0.duration = data.duration }
            return
        }
        Task { @MainActor [weak self] in
            let (l, clips, ov, bpm, key) = await Self.analyse(data)
            guard let self else { return }
            self.updateMeta(path) { m in
                m.stamp = stamp
                m.duration = data.duration
                m.lufs = l.integratedLUFS
                m.lra = l.loudnessRange
                m.truePeak = l.truePeakDb
                m.clips = clips
                m.overview = ov
                m.bpm = bpm > 0 ? bpm : nil
                m.key = key >= 0 ? key : nil
            }
            if self.bTrack != nil { self.applyGainMatch() }
        }
    }

    private func stamp(_ path: String) -> String {
        if let s = stampCache[path] { return s }
        let s = fileStamp(path)
        stampCache[path] = s
        return s
    }

    private func nextUnanalysed() -> String? {
        for pl in playlists {
            for t in pl.tracks where t.path != current?.path && !analysisFailed.contains(t.path) && !MediaKind.isVideo(t.url) {
                let m = meta[t.path]
                if let d = m?.duration, d > 3 * 3600 { continue }
                let s = stamp(t.path)
                if s.isEmpty { continue }
                if m == nil || !(m!.analyzed) || m!.stamp != s { return t.path }
            }
        }
        return nil
    }

    func scheduleAnalysis() {
        guard prefs.bool(forKey: K.analyzeInBackground), analysisTask == nil else { return }
        analysisTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, prefs.bool(forKey: K.analyzeInBackground) {
                guard let self, let path = self.nextUnanalysed() else { break }
                await self.analyseFile(path)
            }
            self?.analysisTask = nil
        }
    }

    @MainActor private func analyseFile(_ path: String) async {
        guard let (data, job) = try? await Decoder.open(URL(fileURLWithPath: path), inMemory: true) else { analysisFailed.insert(path); return }
        while !data.finished {
            try? await Task.sleep(nanoseconds: 60_000_000)
            if Task.isCancelled || !prefs.bool(forKey: K.analyzeInBackground) { job.cancel(); return }
        }
        guard data.frames > 0 else { analysisFailed.insert(path); return }
        let stamp = fileStamp(path)
        stampCache[path] = stamp
        let (l, clips, ov, bpm, key) = await Self.analyse(data)
        updateMeta(path) { m in
            m.stamp = stamp
            m.duration = data.duration
            m.sampleRate = data.sampleRate
            m.channels = data.sourceChannels
            m.bits = data.bits > 0 ? data.bits : nil
            m.codec = data.codec
            m.hasVideo = data.hasVideo
            m.lufs = l.integratedLUFS
            m.lra = l.loudnessRange
            m.truePeak = l.truePeakDb
            m.clips = clips
            m.overview = ov
            m.bpm = bpm > 0 ? bpm : nil
            m.key = key >= 0 ? key : nil
        }
    }

    // MARK: - What plays next

    func pickNext(wrap: Bool) -> Track? {
        guard let pid = playingPlaylist ?? selectedPlaylist, let pl = playlists.first(where: { $0.id == pid }), !pl.tracks.isEmpty else { return nil }
        let tracks = pl.tracks
        guard let c = current, let i = tracks.firstIndex(where: { $0.id == c.id }) else { return tracks.first }
        if shuffle, tracks.count > 1 {
            var j = Int.random(in: 0..<tracks.count - 1)
            if j >= i { j += 1 }
            return tracks[j]
        }
        if i + 1 < tracks.count { return tracks[i + 1] }
        if wrap || repeatMode == 1 || prefs.integer(forKey: K.afterPlaylist) == 1 { return tracks.count > 1 || repeatMode == 1 ? tracks[0] : nil }
        return nil
    }
    func pickPrevious() -> Track? {
        if shuffle, let pid = playingPlaylist ?? selectedPlaylist, let pl = playlists.first(where: { $0.id == pid }) {
            while let last = history.popLast() {
                if let t = pl.tracks.first(where: { $0.id == last }), t.id != current?.id { goingBack = true; return t }
            }
            return nil
        }
        guard let pid = playingPlaylist ?? selectedPlaylist, let pl = playlists.first(where: { $0.id == pid }),
              let c = current, let i = pl.tracks.firstIndex(where: { $0.id == c.id }) else { return nil }
        if i > 0 { return pl.tracks[i - 1] }
        return repeatMode == 1 ? pl.tracks.last : nil
    }

    func invalidateNext() {
        nextToken += 1
        let p = engine.player
        let wasInSlot = nextInSlot
        mc_player_set_track(p, Slot.next, nil, 0, 0, 2, 48000, 1)
        // From here the render can no longer hand over. If it already did (it does that by itself, up to one tick
        // before we hear of it), the "next" buffer is now the playing one: adopt it instead of freeing it.
        if wasInSlot {
            let ev = mc_player_take_event(p)
            if ev == CoreEvent.advanced { advancedToNext(); return }
            if ev != CoreEvent.none { pendingEvent = ev }
        }
        nextJob?.cancel()
        nextTrack = nil; nextAudio = nil; nextJob = nil; nextInSlot = false; nextDone = false
    }

    /// Decodes the following track ahead of time so the hand-over is gapless (or crossfaded).
    func prepareNext() {
        guard nextTrack == nil, decodeDone, !isVideo, let cur = audio, current != nil, repeatMode != 2, !stopAfterCurrent else { return }
        guard prefs.bool(forKey: K.gapless) || prefs.double(forKey: K.crossfade) > 0 else { return }
        guard let n = pickNext(wrap: false), !MediaKind.isVideo(n.url), n.id != current?.id else { return }
        nextTrack = n
        nextToken += 1
        let token = nextToken
        Task { @MainActor [weak self] in
            guard let (data, job) = try? await Decoder.open(n.url) else {
                if let self, token == self.nextToken { self.nextTrack = nil }
                return
            }
            guard let self, token == self.nextToken else { job.cancel(); return }
            guard !data.hasVideo, abs(data.sampleRate - cur.sampleRate) < 0.5 else { job.cancel(); return }   // a different rate needs a restart: no gapless
            self.nextAudio = data
            self.nextJob = job
            self.nextDone = false
            mc_player_set_track(self.engine.player, Slot.next, data.ptr, Int64(data.capacityFrames), Int64(data.frames), 2, data.sampleRate, self.gain(for: n))
            self.nextInSlot = true
        }
    }

    private func advancedToNext() {
        guard let n = nextTrack, let data = nextAudio else { return }
        if let c = current { updateMeta(c.path) { $0.lastPosition = 0 } }
        job?.cancel()
        loadToken += 1
        let token = loadToken
        current = n
        audio = data
        job = nextJob
        decodeDone = false
        decoding = !data.finished
        nextTrack = nil; nextAudio = nil; nextJob = nil; nextInSlot = false; nextDone = false
        duration = data.duration
        loopOn = false
        if prefs.bool(forKey: K.rememberLoops) { loopA = meta[n.path]?.loopA; loopB = meta[n.path]?.loopB } else { loopA = nil; loopB = nil }
        mc_player_set_loop(engine.player, 0, 0, 0)
        updateMeta(n.path) { m in
            m.sampleRate = data.sampleRate; m.channels = data.sourceChannels
            m.bits = data.bits > 0 ? data.bits : nil; m.codec = data.codec; m.hasVideo = false
        }
        clock.peaksVersion += 1
        artwork = nil
        loadArtwork(n, token)
        if stopAfterCurrent { stopAfterCurrent = false; pause(); seek(to: 0) }
        updateNowPlaying()
    }

    private func trackEnded() {
        if let c = current { updateMeta(c.path) { $0.lastPosition = 0 } }
        if stopAfterCurrent {
            stopAfterCurrent = false
            isPlaying = false
            seek(to: 0)
            updateNowPlaying()
            return
        }
        if repeatMode == 2 { seek(to: 0); resume(); return }
        if let n = pickNext(wrap: false) { play(n) }
        else { isPlaying = false; if isVideo { video.pause() }; seek(to: 0); updateNowPlaying() }
    }

    // MARK: - Transport

    func togglePlay() {
        if current == nil {
            if let t = visibleTracks.first { play(t, in: selectedPlaylist) }
            return
        }
        if isPlaying { pause() } else { resume() }
    }
    func resume() {
        guard current != nil, !loading else { return }
        if isVideo {
            guard videoReady else { return }
            if duration > 0, clock.position >= duration - 0.05 { video.seek(0) }
            video.play(rate: speed)
        } else {
            guard let a = audio else { return }
            if !engine.isRunning { engine.configure(rate: a.sampleRate, force: true) }
            if duration > 0, clock.position >= duration - 0.02 { mc_player_seek(engine.player, 0) }
            mc_player_play(engine.player, 1)
        }
        isPlaying = true
        updateNowPlaying()
    }
    func pause() {
        if isVideo { video.pause() } else { mc_player_play(engine.player, 0) }
        isPlaying = false
        savePosition()
        updateNowPlaying()
    }
    func stop() { pause(); seek(to: 0) }
    func seek(to seconds: Double) {
        let t = max(0, min(seconds, max(0, duration - 0.01)))
        if isVideo { if videoReady { video.seek(t) } } else { mc_player_seek(engine.player, t) }
        clock.position = t
        updateNowPlaying()
    }
    func seek(by delta: Double) { seek(to: clock.position + delta) }
    func next() { if let n = pickNext(wrap: true) { play(n) } }
    func previous() {
        if clock.position > 3 { seek(to: 0) } else if let p = pickPrevious() { play(p) } else { seek(to: 0) }
    }
    func setVolume(_ v: Double) {
        volume = max(0, min(1, v))
        let g = Float(volume * volume)
        mc_player_set_volume(engine.player, g)
        video.setVolume(g)
    }
    func setSpeed(_ s: Double) {
        speed = max(0.25, min(4.0, (s * 100).rounded() / 100))
        applySpeed()
    }
    func setSemitones(_ s: Double) {
        semitones = max(-12, min(12, s))
        applySpeed()
    }
    func applySpeed() {
        let keep = prefs.bool(forKey: K.keepPitch)
        engine.setSpeed(speed, semitones: semitones, keepPitch: keep)
        video.setKeepPitch(keep)
        if isVideo, isPlaying { video.play(rate: speed) }
        updateNowPlaying()
    }
    func setMonitor(_ m: Int) {
        monitor = m
        mc_player_set_monitor(engine.player, Int32(m))
    }
    func toggleShuffle() { shuffle.toggle(); invalidateNext(); prepareNext() }
    func cycleRepeat() { repeatMode = (repeatMode + 1) % 3; invalidateNext(); prepareNext() }
    func outputChanged() {
        guard let a = audio, !isVideo else { return }
        engine.configure(rate: a.sampleRate, force: true)
    }

    // MARK: - Loop and markers

    private func snapped(_ t: Double) -> Double {
        guard prefs.bool(forKey: K.snapLoop), let a = audio else { return t }
        return a.zeroCrossing(near: t)
    }
    private func commitLoop() {
        let a = loopA ?? 0, b = loopB ?? 0
        let valid = loopA != nil && loopB != nil && b > a + 0.02
        if !valid { loopOn = false }
        mc_player_set_loop(engine.player, loopOn && valid ? 1 : 0, a, b)
        if prefs.bool(forKey: K.rememberLoops), let c = current { updateMeta(c.path) { $0.loopA = self.loopA; $0.loopB = self.loopB } }
        if loopOn { invalidateNext() } else { prepareNext() }
    }
    func setLoopStart() {
        guard current != nil else { return }
        let t = snapped(clock.position)
        loopA = t
        if let b = loopB, b <= t + 0.02 { loopB = nil }
        commitLoop()
    }
    func setLoopEnd() {
        guard current != nil else { return }
        let t = snapped(clock.position)
        if loopA == nil { loopA = 0 }
        guard let a = loopA, t > a + 0.02 else { return }
        loopB = t
        loopOn = true
        commitLoop()
    }
    func setLoop(_ a: Double, _ b: Double) {
        let lo = snapped(min(a, b)), hi = snapped(max(a, b))
        guard hi > lo + 0.02 else { return }
        loopA = lo; loopB = hi; loopOn = true
        commitLoop()
    }
    func toggleLoop() {
        guard loopA != nil, loopB != nil else { message = "Set the loop first: [ marks the start, ] marks the end (or Shift-drag on the waveform)."; return }
        loopOn.toggle()
        commitLoop()
    }
    func clearLoop() { loopOn = false; loopA = nil; loopB = nil; commitLoop() }

    func exportLoop(bits: Int) {
        guard let d = audio, d.finished, let a = loopA, let b = loopB, let c = current else { message = "Set a loop first (and wait until the file is fully loaded)."; return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(title(c)) loop.wav"
        panel.allowedContentTypes = [.wav]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let f0 = max(0, Int(a * d.sampleRate)), f1 = min(d.frames, Int(b * d.sampleRate))
        guard f1 > f0 else { return }
        let rc = mc_write_wav(url.path, d.ptr + f0 * 2, Int64(f1 - f0), 2, d.sampleRate, Int32(bits))
        message = rc == 0 ? "Loop saved: \(url.lastPathComponent)" : "The loop could not be written."
    }

    func addMarker() {
        guard let c = current else { return }
        let t = clock.position
        updateMeta(c.path) { m in m.markers.append(Marker(time: t, name: "Marker \(m.markers.count + 1)")) }
        clock.peaksVersion += 1
    }
    func removeMarker(_ id: UUID) {
        guard let c = current else { return }
        updateMeta(c.path) { $0.markers.removeAll { $0.id == id } }
        clock.peaksVersion += 1
    }
    func renameMarker(_ id: UUID, _ name: String) {
        guard let c = current else { return }
        updateMeta(c.path) { m in if let i = m.markers.firstIndex(where: { $0.id == id }) { m.markers[i].name = name } }
        clock.peaksVersion += 1
    }
    func jumpMarker(forward: Bool) {
        let ms = markers, pos = clock.position
        if forward { if let m = ms.first(where: { $0.time > pos + 0.05 }) { seek(to: m.time) } }
        else if let m = ms.last(where: { $0.time < pos - 0.5 }) { seek(to: m.time) } else { seek(to: 0) }
    }

    // MARK: - A/B

    func setB(_ t: Track) {
        guard !isVideo, audio != nil, t.id != current?.id else { message = "A/B works between two audio files: play one, then choose the other as B."; return }
        clearB()
        bTrack = t
        bToken += 1
        let token = bToken
        Task { @MainActor [weak self] in
            guard let (data, job) = try? await Decoder.open(t.url) else {
                if let self, token == self.bToken { self.bTrack = nil; self.message = "The B file could not be opened." }
                return
            }
            guard let self, token == self.bToken else { job.cancel(); return }
            if let a = self.audio, abs(a.sampleRate - data.sampleRate) >= 0.5 {
                // the comparison must be fair: B would have to be resampled on the fly
                job.cancel()
                self.bTrack = nil
                self.message = "A/B needs the same sample rate: this file is \(rateString(a.sampleRate)), B is \(rateString(data.sampleRate))."
                return
            }
            self.bAudio = data
            self.bJob = job
            self.bDone = false
            mc_player_set_track(self.engine.player, Slot.b, data.ptr, Int64(data.capacityFrames), Int64(data.frames), 2, data.sampleRate, 1)
        }
    }
    func clearB() {
        bToken += 1
        bJob?.cancel()
        mc_player_set_track(engine.player, Slot.b, nil, 0, 0, 2, 48000, 1)
        bAudio = nil; bJob = nil; bTrack = nil; bActive = false; bDone = false; bLufs = nil
        if let c = current, audio != nil { mc_player_set_gain(engine.player, Slot.a, gain(for: c)) }
    }
    func toggleAB() {
        guard let b = bAudio else { message = "Choose a B file first: right-click a track and pick “Compare as B”."; return }
        if !bActive, b.finished, clock.position >= b.duration - 0.05 { message = "B is shorter than this position."; return }
        bActive.toggle()
        abSettle = 6
        mc_player_set_active(engine.player, bActive ? Slot.b : Slot.a)
    }
    func applyGainMatch() {
        guard let c = current, bTrack != nil else { return }
        var ga = gain(for: c), gb: Float = 1
        if gainMatch, let la = meta[c.path]?.lufs, let lb = bLufs, la > -70, lb > -70 {
            let diff = la - lb
            if diff < 0 { gb = Float(pow(10.0, diff / 20.0)) } else { ga *= Float(pow(10.0, -diff / 20.0)) }
        }
        mc_player_set_gain(engine.player, Slot.a, ga)
        mc_player_set_gain(engine.player, Slot.b, gb)
    }
    var gainMatchText: String {
        guard let c = current, let la = meta[c.path]?.lufs, let lb = bLufs, la > -70, lb > -70 else { return "" }
        let d = la - lb
        return String(format: "%@ %@%.1f dB", d < 0 ? "B" : "A", "\u{2212}", abs(d))
    }

    // MARK: - Sleep timer

    func setSleep(minutes: Int?) {
        sleepUntil = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
    }

    // MARK: - Video extras

    func saveSnapshot() {
        guard isVideo, videoReady, let c = current else { return }
        let pos = clock.position
        if video.usingMpv {
            let jpg = (prefs.string(forKey: K.snapshotFormat) ?? "png") == "jpg"
            var dir = URL(fileURLWithPath: prefs.string(forKey: K.snapshotFolder) ?? "")
            if (prefs.string(forKey: K.snapshotFolder) ?? "").isEmpty || !FileManager.default.isWritableFile(atPath: dir.path) {
                dir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory())
            }
            let name = "\(c.fileName) \(timeString(pos).replacingOccurrences(of: ":", with: "-")).\(jpg ? "jpg" : "png")"
            video.mpv.snapshot(to: dir.appendingPathComponent(name)) { [weak self] ok in
                self?.message = ok ? "Snapshot saved: \(name)" : "The snapshot could not be saved."
            }
            return
        }
        Task { @MainActor [weak self] in
            guard let self, let cg = await self.video.snapshot() else { return }
            let rep = NSBitmapImageRep(cgImage: cg)
            let jpg = (prefs.string(forKey: K.snapshotFormat) ?? "png") == "jpg"
            var props: [NSBitmapImageRep.PropertyKey: Any] = [:]
            if jpg { props[.compressionFactor] = 0.92 }
            guard let data = rep.representation(using: jpg ? .jpeg : .png, properties: props) else { return }
            var dir = URL(fileURLWithPath: prefs.string(forKey: K.snapshotFolder) ?? "")
            if (prefs.string(forKey: K.snapshotFolder) ?? "").isEmpty || !FileManager.default.isWritableFile(atPath: dir.path) {
                dir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory())
            }
            let name = "\(c.fileName) \(timeString(pos).replacingOccurrences(of: ":", with: "-")).\(jpg ? "jpg" : "png")"
            let url = dir.appendingPathComponent(name)
            do { try data.write(to: url); self.message = "Snapshot saved: \(name)" }
            catch { self.message = "The snapshot could not be saved." }
        }
    }

    // MARK: - Now Playing / media keys

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlay(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { self?.seek(to: e.positionTime) }
            return .success
        }
    }
    func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let c = current else { center.nowPlayingInfo = nil; center.playbackState = .stopped; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title(c),
            MPMediaItemPropertyArtist: artist(c),
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speed : 0.0,
        ]
        if let art = artwork { info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: art.size) { _ in art } }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    /// Peaks of the current file for a time range (used by the waveform views). channel -1 = both together.
    func peaks(from t0: Double, to t1: Double, columns: Int, channel: Int, min mn: inout [Float], max mx: inout [Float]) -> Bool {
        guard let a = audio, columns > 0, mn.count >= columns, mx.count >= columns else { return false }
        let f0 = Int64(t0 * a.sampleRate), f1 = Int64(t1 * a.sampleRate)
        mc_peaks_query(a.peaks, a.ptr, f0, max(f0 + 1, f1), Int32(columns), Int32(channel), &mn, &mx)
        return true
    }

    /// RMS of the same columns (the solid body of the waveform).
    func rmsColumns(from t0: Double, to t1: Double, columns: Int, channel: Int, into rms: inout [Float]) -> Bool {
        guard let a = audio, columns > 0, rms.count >= columns else { return false }
        let f0 = Int64(t0 * a.sampleRate), f1 = Int64(t1 * a.sampleRate)
        mc_peaks_query_rms(a.peaks, a.ptr, f0, max(f0 + 1, f1), Int32(columns), Int32(channel), &rms)
        return true
    }
}

/// Watches a folder for new files (kqueue on the folder itself; sub-folders are picked up on the next change or launch).
final class FolderWatcher {
    let path: String
    private var source: DispatchSourceFileSystemObject?
    private var pending = false

    init(path: String, onChange: @escaping () -> Void) {
        self.path = path
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        s.setEventHandler { [weak self] in
            guard let self, !self.pending else { return }
            self.pending = true
            // files are often still being copied: look a little later
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.pending = false
                onChange()
            }
        }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }
    func stop() { source?.cancel(); source = nil }
    deinit { source?.cancel() }
}
