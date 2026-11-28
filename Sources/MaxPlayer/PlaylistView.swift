import SwiftUI
import AppKit

struct PlaylistView: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var ui: UIState
    var compact = false
    @LocalState private var renaming: UUID? = nil
    @LocalState private var newName = ""
    @AppStorage(K.confirmRemove) private var confirmRemove = false
    @LocalState private var pendingRemove: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            tabs
                .padding(.horizontal, compact ? 10 : 24)
                .padding(.top, compact ? 10 : 0)
                .padding(.bottom, 6)
            list
        }
        .alert("Rename playlist", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let id = renaming { player.renamePlaylist(id, newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("Remove \(pendingRemove.count) track(s) from this playlist?", isPresented: Binding(get: { !pendingRemove.isEmpty }, set: { if !$0 { pendingRemove = [] } })) {
            Button("Remove", role: .destructive) { player.remove(pendingRemove); pendingRemove = [] }
            Button("Cancel", role: .cancel) { pendingRemove = [] }
        } message: { Text("The files themselves stay on the disk.") }
    }

    // MARK: tabs

    private var tabs: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(player.playlists) { pl in
                        let on = pl.id == player.selectedPlaylist
                        Button { player.selectedPlaylist = pl.id; player.selection = [] } label: {
                            HStack(spacing: 5) {
                                if pl.watchedFolder != nil { Image(systemName: "eye").font(.system(size: 9.5)) }
                                Text(pl.name).lineLimit(1)
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(on ? Color.primary : Color.secondary)
                            .padding(.horizontal, 13)
                            .frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Color.primary.opacity(0.16) : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu { tabMenu(pl) }
                        .dropDestination(for: URL.self) { urls, _ in player.add(urls: urls, to: pl.id, play: false); return true }
                    }
                    Button { player.newPlaylist() } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("New playlist")
                }
                .padding(3)
            }
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.07)))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: compact ? .infinity : 560, alignment: .leading)
            if !compact {
                Spacer(minLength: 0)
                Text(summary).font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
    }

    private var summary: String {
        let tracks = player.visibleTracks
        guard !tracks.isEmpty else { return "Drop files or folders here" }
        let total = tracks.reduce(0.0) { $0 + (player.meta[$1.path]?.duration ?? 0) }
        return "\(tracks.count) item\(tracks.count == 1 ? "" : "s") · \(total >= 3600 ? timeString(total) : "\(Int((total / 60).rounded())) min")"
    }

    @ViewBuilder private func tabMenu(_ pl: Playlist) -> some View {
        Button("Rename…") { newName = pl.name; renaming = pl.id }
        Button("Add Files…") { player.selectedPlaylist = pl.id; player.openPanel() }
        Divider()
        if let f = pl.watchedFolder {
            Text("Watching: \((f as NSString).lastPathComponent)")
            Button("Rescan Now") { player.rescan(pl.id) }
            Button("Stop Watching the Folder") { player.setWatchedFolder(pl.id, nil) }
        } else {
            Button("Watch a Folder…") { if let p = chooseFolder() { player.setWatchedFolder(pl.id, p) } }
        }
        Divider()
        Button("Convert All…") { ConverterWindowController.shared.show(adding: pl.tracks.map { $0.url }) }.disabled(pl.tracks.isEmpty)
        Button("Remove All Tracks") { player.selectedPlaylist = pl.id; player.clearPlaylist() }.disabled(pl.tracks.isEmpty)
        Button("Delete Playlist", role: .destructive) { player.deletePlaylist(pl.id) }
    }

    // MARK: rows

    private var list: some View {
        let tracks = player.visibleTracks
        // rows can be dragged into another order, except while a search hides some of them
        let reorder: ((IndexSet, Int) -> Void)? = player.search.isEmpty ? { src, dst in player.move(from: src, to: dst) } : nil
        return List(selection: $player.selection) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, t in
                TrackRow(track: t, index: index + 1, compact: compact)
                    .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6))
                    // our own selection look (the system's blue bar hid the coloured title of the playing track)
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(rowFill(t))
                            .padding(.horizontal, compact ? 4 : 14)
                    )
                    .tag(t.id)
            }
            .onMove(perform: reorder)
            // room for the floating controls
            if !compact { Color.clear.frame(height: 76).listRowBackground(Color.clear).listRowSeparator(.hidden) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 36)
        .contextMenu(forSelectionType: UUID.self) { ids in
            rowMenu(ids)
        } primaryAction: { ids in
            if let id = ids.first, let t = tracks.first(where: { $0.id == id }) { player.play(t, in: player.selectedPlaylist) }
        }
        .onDeleteCommand { askRemove(player.selection) }
    }

    /// Playing row: a tint of the accent; selected row: a soft grey; both: a stronger tint.
    private func rowFill(_ t: Track) -> Color {
        let playing = player.current?.id == t.id, selected = player.selection.contains(t.id)
        if playing { return player.accent.opacity(selected ? 0.24 : 0.14) }
        return selected ? Color.primary.opacity(0.09) : Color.clear
    }

    private func askRemove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        if confirmRemove { pendingRemove = ids } else { player.remove(ids) }
    }

    @ViewBuilder private func rowMenu(_ ids: Set<UUID>) -> some View {
        let tracks = player.visibleTracks.filter { ids.contains($0.id) }
        if let first = tracks.first {
            Button("Play") { player.play(first, in: player.selectedPlaylist) }
            if tracks.count == 1 {
                Button("Compare as B (A/B)") { player.setB(first) }.disabled(player.current == nil || player.current?.id == first.id || player.isVideo)
            }
            Divider()
            Button("Edit Tags…") { ui.sheet = .tags(first) }.disabled(tracks.count != 1)
            Button("Convert…") { ConverterWindowController.shared.show(adding: tracks.map { $0.url }) }
            Menu("Colour") {
                Button("Automatic") { player.setColor(nil, for: tracks) }
                Divider()
                ForEach(0..<WaveColor.count, id: \.self) { i in Button(WaveColor.names[i]) { player.setColor(i, for: tracks) } }
            }
            if player.playlists.count > 1 {
                Menu("Add to Playlist") {
                    ForEach(player.playlists.filter { $0.id != player.selectedPlaylist }) { pl in
                        Button(pl.name) { player.add(urls: tracks.map(\.url), to: pl.id, play: false) }
                    }
                }
            }
            Divider()
            Button("Show in Finder") { player.reveal(first) }
            Button("Remove from Playlist") { askRemove(ids) }
        }
    }
}

func chooseFolder() -> String? {
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = false
    p.allowsMultipleSelection = false
    p.prompt = "Choose"
    return p.runModal() == .OK ? p.url?.path : nil
}

struct TrackRow: View {
    @EnvironmentObject var player: PlayerController
    let track: Track
    let index: Int
    var compact = false

    var body: some View {
        let m = player.meta[track.path]
        let playing = player.current?.id == track.id
        HStack(spacing: 12) {
            Group {
                if playing { Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(player.accent) }
                else { Text("\(index)").foregroundStyle(.tertiary) }
            }
            .font(.system(size: 11.5).monospacedDigit())
            .frame(width: 24)
            HStack(spacing: 5) {
                Text(player.title(track)).fontWeight(.medium).foregroundStyle(playing ? player.accent : Color.primary).lineLimit(1)
                if let a = m?.artist, !a.isEmpty { Text("— \(a)").foregroundStyle(.secondary).lineLimit(1) }
                if player.bTrack?.id == track.id {
                    Text("B").font(.system(size: 10, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(player.accent.opacity(0.3)))
                }
            }
            Spacer(minLength: 6)
            if !compact {
                Text(detail(m)).font(.system(size: 11.5)).foregroundStyle(.tertiary).frame(width: 96, alignment: .leading).lineLimit(1)
            }
            Text(m?.duration.map { timeString($0) } ?? "").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
        }
        .font(.system(size: 13))
        .frame(height: 36)
        .contentShape(Rectangle())
    }

    private func detail(_ m: TrackMeta?) -> String {
        var s = track.ext
        if let b = m?.bits, b > 0, let r = m?.sampleRate, r > 0 { s += String(format: " · %d/%g", b, r / 1000) }
        else if let r = m?.sampleRate, r > 0 { s += String(format: " · %g k", r / 1000) }
        return s
    }
}
