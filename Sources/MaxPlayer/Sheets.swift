import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Converter

final class ConverterModel: ObservableObject {
    struct Item: Identifiable {
        let id = UUID()
        let track: Track
        var progress: Double = 0
        var state = "Waiting"
        var done = false
        var failed = false
    }
    @Published var items: [Item] = []
    @Published var running = false
    private var process: Process?
    private var cancelled = false

    func prepare(_ tracks: [Track]) { if items.isEmpty { items = tracks.map { Item(track: $0) } } }

    /// A free file name in `folder` for `base.ext` that is not the source itself.
    static func outputURL(folder: URL, base: String, ext: String, source: URL) -> URL {
        var url = folder.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) || url.path == source.path {
            url = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    func start(format: ConvertFormat, sampleRate: Int, folder: URL?, durations: [String: Double]) {
        guard !running, let tool = FFmpeg.ffmpeg else { return }
        running = true
        cancelled = false
        let work = items
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            for (i, item) in work.enumerated() {
                guard let self else { return }
                if self.cancelled { break }
                if item.done { continue }
                let src = item.track.url
                let dir = folder ?? src.deletingLastPathComponent()
                let out = ConverterModel.outputURL(folder: dir, base: item.track.fileName, ext: format.ext, source: src)
                let total = max(0.1, durations[item.track.path] ?? 0)
                DispatchQueue.main.async { self.items[i].state = "Converting"; self.items[i].failed = false }
                let args = FFmpegJobs.convertArgs(input: src.path, output: out.path, format: format, sampleRate: sampleRate)
                let r = FFmpeg.run(tool, args, onErrLine: { line in
                    if let s = FFmpeg.progressSeconds(line) { DispatchQueue.main.async { self.items[i].progress = min(1, s / total) } }
                }, register: { p in self.process = p })
                self.process = nil
                let ok = r.status == 0 && !self.cancelled
                if !ok { try? FileManager.default.removeItem(at: out) }
                let lines = r.err.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init)
                let lastLine = lines.last(where: { $0.contains("Error") || $0.contains("Invalid") }) ?? lines.last ?? ""
                DispatchQueue.main.async {
                    self.items[i].progress = ok ? 1 : 0
                    self.items[i].done = ok
                    self.items[i].failed = !ok
                    self.items[i].state = ok ? "Done: \(out.lastPathComponent)" : (self.cancelled ? "Cancelled" : "Failed. \(lastLine)")
                }
            }
            DispatchQueue.main.async { self?.running = false }
        }
    }

    func cancel() {
        cancelled = true
        process?.terminate()
    }
}

struct ConverterSheet: View {
    let tracks: [Track]
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = ConverterModel()
    @LocalState private var formatID = "wav24"
    @LocalState private var sampleRate = 0
    @LocalState private var sameFolder = true
    @LocalState private var folder: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Convert").font(.title3.bold())
            if !FFmpeg.available {
                Text(FFmpeg.installHint).foregroundStyle(.orange).textSelection(.enabled)
            }
            List(model.items) { item in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(player.title(item.track)).lineLimit(1)
                        Spacer()
                        Text(item.track.ext).foregroundStyle(.secondary).font(.caption)
                    }
                    if item.state == "Converting" { ProgressView(value: item.progress).controlSize(.small) }
                    else { Text(item.state).font(.caption).foregroundStyle(item.failed ? Color.red : Color.secondary).lineLimit(2) }
                }
            }
            .frame(minHeight: 150, maxHeight: 240)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            Form {
                Picker("Format", selection: $formatID) {
                    ForEach(ConvertFormat.all) { f in Text(f.name).tag(f.id) }
                }
                Picker("Sample rate", selection: $sampleRate) {
                    Text("Keep the original").tag(0)
                    Text("44.1 kHz").tag(44100)
                    Text("48 kHz").tag(48000)
                    Text("88.2 kHz").tag(88200)
                    Text("96 kHz").tag(96000)
                }
                Toggle("Save next to the original files", isOn: $sameFolder)
                if !sameFolder {
                    LabeledContent("Folder") {
                        HStack {
                            Text(folder.isEmpty ? "Not chosen" : folder).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                            Button("Choose…") { if let f = chooseFolder() { folder = f } }
                        }
                    }
                }
            }
            Text("Videos are converted to audio only. Tags are kept. MP3 goes up to 48 kHz; Opus is always 48 kHz.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                if model.running { Button("Cancel") { model.cancel() } }
                Button("Close") { model.cancel(); dismiss() }
                Button("Convert") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.running || !FFmpeg.available || (!sameFolder && folder.isEmpty) || model.items.allSatisfy { $0.done })
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { model.prepare(tracks) }
    }

    private func start() {
        guard let format = ConvertFormat.all.first(where: { $0.id == formatID }) else { return }
        var durations: [String: Double] = [:]
        for t in tracks { durations[t.path] = player.meta[t.path]?.duration ?? 0 }
        model.start(format: format, sampleRate: sampleRate, folder: sameFolder ? nil : URL(fileURLWithPath: folder), durations: durations)
    }
}

// MARK: - Tags

struct TagEditorSheet: View {
    let track: Track
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    @LocalState private var title = ""
    @LocalState private var artist = ""
    @LocalState private var album = ""
    @LocalState private var coverPath: String? = nil
    @LocalState private var coverImage: NSImage? = nil
    @LocalState private var saving = false
    @LocalState private var error: String? = nil

    private var coverSupported: Bool { ["mp3", "m4a", "flac"].contains(track.url.pathExtension.lowercased()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit Tags").font(.title3.bold())
            Text(track.url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.08))
                        if let img = coverImage { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
                        else { Image(systemName: "photo").font(.title).foregroundStyle(.secondary) }
                    }
                    .frame(width: 110, height: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    Button("Cover…") { chooseCover() }.controlSize(.small).disabled(!coverSupported)
                    if !coverSupported { Text("Covers: MP3, M4A, FLAC").font(.system(size: 10)).foregroundStyle(.secondary) }
                }
                Form {
                    TextField("Title", text: $title)
                    TextField("Artist", text: $artist)
                    TextField("Album", text: $album)
                }
            }
            if !FFmpeg.available { Text(FFmpeg.installHint).foregroundStyle(.orange).font(.caption).textSelection(.enabled) }
            if let error { Text(error).foregroundStyle(.red).font(.caption).lineLimit(3) }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(saving || !FFmpeg.available)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onAppear {
            let m = player.meta[track.path]
            title = m?.title ?? ""
            artist = m?.artist ?? ""
            album = m?.album ?? ""
            if player.current?.id == track.id { coverImage = player.artwork }
        }
        .task {
            if coverImage == nil, let d = await Tags.artwork(track.url) { coverImage = NSImage(data: d) }
        }
    }

    private func chooseCover() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.jpeg, .png]
        p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let u = p.url else { return }
        coverPath = u.path
        coverImage = NSImage(contentsOf: u)
    }

    private func save() {
        guard let tool = FFmpeg.ffmpeg else { return }
        saving = true
        error = nil
        let src = track.url
        let tmp = src.deletingLastPathComponent().appendingPathComponent(".maxplayer-\(UUID().uuidString).\(src.pathExtension)")
        let args = FFmpegJobs.tagArgs(input: src.path, output: tmp.path, title: title, artist: artist, album: album, cover: coverPath)
        let (t, a, al, cover) = (title, artist, album, coverImage)
        let hadCover = coverPath != nil
        DispatchQueue.global(qos: .userInitiated).async {
            let r = FFmpeg.run(tool, args)
            var failure: String?
            if r.status == 0, FileManager.default.fileExists(atPath: tmp.path) {
                do { _ = try FileManager.default.replaceItemAt(src, withItemAt: tmp) }
                catch { failure = "The file could not be replaced: \(error.localizedDescription)" }
            } else {
                failure = "ffmpeg could not write the tags. " + (r.err.split(separator: "\n").last.map(String.init) ?? "")
            }
            if failure != nil { try? FileManager.default.removeItem(at: tmp) }
            DispatchQueue.main.async {
                saving = false
                if let failure { error = failure; return }
                player.updateMeta(track.path) { m in
                    m.title = t.isEmpty ? nil : t
                    m.artist = a.isEmpty ? nil : a
                    m.album = al.isEmpty ? nil : al
                    if m.analyzed { m.stamp = fileStamp(track.path) }      // the audio is the same: keep the analysis
                }
                if hadCover, player.current?.id == track.id { player.artwork = cover?.resized(max: 600) }
                player.updateNowPlaying()
                dismiss()
            }
        }
    }
}
