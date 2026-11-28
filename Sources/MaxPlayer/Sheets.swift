import SwiftUI
import AppKit
import UniformTypeIdentifiers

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
