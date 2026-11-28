import SwiftUI
import AppKit

// MARK: - Model (lives apart from the player: no track of the player is touched)

final class ConverterModel: ObservableObject {
    static let shared = ConverterModel()

    struct Item: Identifiable {
        let id = UUID()
        let url: URL
        var duration: Double = 0
        var progress: Double = 0
        var state = "Waiting"
        var done = false
        var failed = false
        var name: String { url.deletingPathExtension().lastPathComponent }
    }
    @Published var items: [Item] = []
    @Published var running = false
    private var process: Process?
    private var cancelled = false

    /// Adds files (folders are walked). A file that is already in the list is skipped.
    func add(urls: [URL]) {
        let files = mediaFiles(in: urls, recursive: true)
        let known = Set(items.map { $0.url.path })
        let fresh = files.filter { !known.contains($0.path) }
        guard !fresh.isEmpty else { return }
        let added = fresh.map { Item(url: $0) }
        items.append(contentsOf: added)
        // lengths for the progress bars, read in the background
        DispatchQueue.global(qos: .utility).async { [weak self] in
            for it in added {
                let d = FFmpeg.probe(it.url)?.duration ?? 0
                DispatchQueue.main.async {
                    if let self, let i = self.items.firstIndex(where: { $0.id == it.id }) { self.items[i].duration = d }
                }
            }
        }
    }

    func remove(_ ids: Set<UUID>) {
        guard !running else { return }
        items.removeAll { ids.contains($0.id) }
    }

    func clear() {
        guard !running else { return }
        items.removeAll()
    }

    func clearDone() {
        guard !running else { return }
        items.removeAll { $0.done }
    }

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

    func start(format: ConvertFormat, sampleRate: Int, folder: URL?) {
        guard !running, let tool = FFmpeg.ffmpeg else { return }
        running = true
        cancelled = false
        let work = items
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            for item in work {
                guard let self else { return }
                if self.cancelled { break }
                if item.done { continue }
                let src = item.url
                let dir = folder ?? src.deletingLastPathComponent()
                let out = ConverterModel.outputURL(folder: dir, base: item.name, ext: format.ext, source: src)
                let id = item.id
                DispatchQueue.main.async { self.update(id) { $0.state = "Converting"; $0.failed = false; $0.progress = 0 } }
                let total = max(0.1, item.duration)
                let args = FFmpegJobs.convertArgs(input: src.path, output: out.path, format: format, sampleRate: sampleRate)
                let r = FFmpeg.run(tool, args, onErrLine: { line in
                    if let s = FFmpeg.progressSeconds(line) { DispatchQueue.main.async { self.update(id) { $0.progress = min(1, s / total) } } }
                }, register: { p in self.process = p })
                self.process = nil
                let ok = r.status == 0 && !self.cancelled
                if !ok { try? FileManager.default.removeItem(at: out) }
                let lines = r.err.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init)
                let lastLine = lines.last(where: { $0.contains("Error") || $0.contains("Invalid") }) ?? lines.last ?? ""
                let cancelledNow = self.cancelled
                DispatchQueue.main.async {
                    self.update(id) {
                        $0.progress = ok ? 1 : 0
                        $0.done = ok
                        $0.failed = !ok
                        $0.state = ok ? "Done: \(out.lastPathComponent)" : (cancelledNow ? "Cancelled" : "Failed. \(lastLine)")
                    }
                }
            }
            DispatchQueue.main.async { self?.running = false }
        }
    }

    private func update(_ id: UUID, _ change: (inout Item) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) { change(&items[i]) }
    }

    func cancel() {
        cancelled = true
        process?.terminate()
    }
}

// MARK: - Window

/// The converter has a window of its own. It does not know the player: files dropped here are converted,
/// and whatever plays in the main window keeps playing.
final class ConverterWindowController {
    static let shared = ConverterWindowController()
    private var window: NSWindow?

    /// Opens (or raises) the window; `urls` are put in the list.
    func show(adding urls: [URL] = []) {
        let model = ConverterModel.shared
        if !urls.isEmpty { model.add(urls: urls) }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 620),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "Convert"
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 500, height: 520)
            MainActor.assumeIsolated {
                w.contentView = NSHostingView(rootView: ConverterView().environmentObject(model))
            }
            w.setFrameAutosaveName("MaxPlayerConverter")
            if !w.setFrameUsingName("MaxPlayerConverter") { w.center() }
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - View

struct ConverterView: View {
    @EnvironmentObject var model: ConverterModel
    @LocalState private var formatID = "wav24"
    @LocalState private var sampleRate = 0
    @LocalState private var sameFolder = true
    @LocalState private var folder: String = ""
    @LocalState private var selection = Set<UUID>()
    @LocalState private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !FFmpeg.available {
                Text(FFmpeg.installHint).foregroundStyle(.orange).textSelection(.enabled)
            }
            ZStack {
                if model.items.isEmpty { emptyDrop } else { list }
                if targeted {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                        .background(Color.accentColor.opacity(0.08).clipShape(RoundedRectangle(cornerRadius: 12)))
                        .allowsHitTesting(false)
                }
            }
            .frame(maxHeight: .infinity)
            .dropDestination(for: URL.self, action: { urls, _ in
                model.add(urls: urls)
                return true
            }, isTargeted: { targeted = $0 })

            HStack {
                Button("Add Files…") { addFiles() }
                Button("Remove") { model.remove(selection); selection = [] }.disabled(selection.isEmpty || model.running)
                Button("Clear Finished") { model.clearDone() }.disabled(!model.items.contains { $0.done } || model.running)
                Spacer()
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            .controlSize(.small)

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
            Text("Videos are converted to audio only. Tags are kept. MP3 goes up to 48 kHz; Opus is always 48 kHz.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                if model.running { Button("Cancel") { model.cancel() } }
                Button("Convert") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.running || !FFmpeg.available || (!sameFolder && folder.isEmpty) || model.items.allSatisfy { $0.done })
            }
        }
        .padding(20)
        .frame(minWidth: 500, minHeight: 520)
    }

    private var summary: String {
        let n = model.items.count
        let d = model.items.filter { $0.done }.count
        return n == 0 ? "" : "\(d) / \(n) done"
    }

    private var emptyDrop: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.doc").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            Text("Drop audio or video files here").font(.headline)
            Text("As many as you like, or whole folders").font(.caption).foregroundStyle(.secondary)
            Button("Add Files…") { addFiles() }.padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])))
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(model.items) { item in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(item.url.pathExtension.uppercased()).foregroundStyle(.secondary).font(.caption)
                    }
                    if item.state == "Converting" { ProgressView(value: item.progress).controlSize(.small) }
                    else { Text(item.state).font(.caption).foregroundStyle(item.failed ? Color.red : Color.secondary).lineLimit(2) }
                }
                .tag(item.id)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func addFiles() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        p.prompt = "Add"
        if p.runModal() == .OK { model.add(urls: p.urls) }
    }

    private func start() {
        guard let format = ConvertFormat.all.first(where: { $0.id == formatID }) else { return }
        model.start(format: format, sampleRate: sampleRate, folder: sameFolder ? nil : URL(fileURLWithPath: folder))
    }
}
