import SwiftUI
import AppKit

let appVersion: String = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
let updateRepo = "maxburonov/max-player"

// MARK: - Preference keys (UserDefaults)
enum K {
    // general
    static let restoreSession = "restoreSession", analyzeInBackground = "analyzeInBackground", confirmRemove = "confirmRemove"
    // playback
    static let gapless = "gapless", crossfade = "crossfade", rememberPosition = "rememberPosition"
    static let afterPlaylist = "afterPlaylist"          // 0 stop, 1 repeat playlist
    static let openIn = "openIn"                        // 0 replace the playlist, 1 new playlist, 2 add to the playlist
    static let normalization = "normalization"          // 0 off, else target LUFS (-14, -16, -23)
    static let showLoudness = "showLoudness", preventClipping = "preventClipping"
    static let keepPitch = "keepPitch", speedStep = "speedStep", seekStep = "seekStep"
    static let snapLoop = "snapLoop", rememberLoops = "rememberLoops"
    static let volume = "volume", shuffle = "shuffle", repeatMode = "repeatMode"   // 0 off, 1 all, 2 one
    // audio output
    static let outputDevice = "outputDeviceName", matchSampleRate = "matchSampleRate", exclusiveMode = "exclusiveMode"
    // equalizer
    static let eqEnabled = "eqEnabled", eqGains = "eqGains", eqPreamp = "eqPreamp", eqPreset = "eqPreset"
    // waveform
    static let waveColor = "waveColor", colorPerTrack = "colorPerTrack", stereoSplit = "stereoSplit"
    static let showClipping = "showClipping", showMarkers = "showMarkers", cacheFolder = "cacheFolder"
    // video
    static let subtitlesOn = "subtitlesOn", subtitleLanguage = "subtitleLanguage", audioLanguage = "audioLanguage"
    static let snapshotFolder = "snapshotFolder", snapshotFormat = "snapshotFormat", ffmpegPath = "ffmpegPath"
    // library
    static let includeSubfolders = "includeSubfolders", addAudio = "addAudio", addVideo = "addVideo"
    // appearance
    static let theme = "theme"                          // 0 dark, 1 light, 2 system
    static let glass = "glass"                          // 0 light, 1 medium, 2 strong
    static let accentFollowsWave = "accentFollowsWave"
    // mini player
    static let miniOnTop = "miniOnTop", miniOpacity = "miniOpacity", miniWave = "miniWave"
    // updates
    static let autoCheckUpdates = "autoCheckUpdates", lastUpdateCheck = "lastUpdateCheck"
    static let shortcuts = "shortcuts"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            restoreSession: true, analyzeInBackground: true, confirmRemove: false,
            gapless: true, crossfade: 0.0, rememberPosition: false, afterPlaylist: 0, openIn: 0,
            normalization: 0, showLoudness: true, preventClipping: true,
            keepPitch: true, speedStep: 5, seekStep: 5.0, snapLoop: true, rememberLoops: true,
            volume: 1.0, shuffle: false, repeatMode: 0,
            outputDevice: "", matchSampleRate: true, exclusiveMode: false,
            eqEnabled: false, eqPreamp: 0.0, eqPreset: "Flat",
            waveColor: 9, colorPerTrack: false, stereoSplit: false, showClipping: true, showMarkers: true, cacheFolder: "",
            subtitlesOn: false, subtitleLanguage: "", audioLanguage: "", snapshotFolder: "", snapshotFormat: "png", ffmpegPath: "",
            includeSubfolders: true, addAudio: true, addVideo: true,
            theme: 0, glass: 1, accentFollowsWave: true,
            miniOnTop: true, miniOpacity: 1.0, miniWave: true,
            autoCheckUpdates: true,
        ])
    }
}

var prefs: UserDefaults { UserDefaults.standard }

/// View-local state. In the macOS 27 SDK `@State` is a macro whose compiler plug-in ships only with the full Xcode;
/// the Command Line Tools alone cannot expand it. This alias names the property wrapper type itself, which builds
/// with either toolchain and behaves exactly the same.
typealias LocalState<Value> = SwiftUI.State<Value>

// MaxCore constants with the integer type its functions take
enum Slot { static let a: Int32 = 0; static let b: Int32 = 1; static let next: Int32 = 2 }
enum CoreEvent { static let none: Int32 = 0; static let ended: Int32 = 1; static let advanced: Int32 = 2 }

// MARK: - Colours (the 16 track colours of Max Studio, default preset)
struct WaveColor {
    static let names = ["Crimson", "Orange", "Amber", "Lime", "Green", "Teal", "Cyan", "Blue",
                        "Indigo", "Violet", "Magenta", "Pink", "Brown", "Slate", "Steel", "Graphite"]
    static let hex: [UInt32] = [0xcc2b3b, 0xd36d1c, 0xcba212, 0x84b521, 0x2bb250, 0x11c9a4, 0x0997cc, 0x1671b7,
                                0x4643d7, 0x7638d3, 0xc728c9, 0xd12f7c, 0xa6692e, 0x5e6f8c, 0x7b8796, 0x4e545e]
    static func ns(_ i: Int) -> NSColor {
        let h = hex[((i % 16) + 16) % 16]
        return NSColor(srgbRed: CGFloat((h >> 16) & 0xff) / 255, green: CGFloat((h >> 8) & 0xff) / 255, blue: CGFloat(h & 0xff) / 255, alpha: 1)
    }
    static func color(_ i: Int) -> Color { Color(nsColor: ns(i)) }
    /// The same hue, brighter and fuller: the palette colours were made for clip backgrounds, on a dark window
    /// they need more light to look rich.
    static func vivid(_ i: Int) -> NSColor {
        let c = ns(i).usingColorSpace(.deviceRGB) ?? ns(i)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if s < 0.25 { return NSColor(deviceHue: h, saturation: s, brightness: min(1, b * 1.25 + 0.08), alpha: 1) }   // the greys stay grey
        return NSColor(deviceHue: h, saturation: min(1, s * 1.08 + 0.04), brightness: min(1, b * 1.22 + 0.1), alpha: 1)
    }
    static func vividColor(_ i: Int) -> Color { Color(nsColor: vivid(i)) }
}

// MARK: - Formatting
func timeString(_ seconds: Double, tenths: Bool = false) -> String {
    guard seconds.isFinite else { return "0:00" }
    let neg = seconds < 0
    let s = abs(seconds)
    let total = Int(s)
    let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
    var out = h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    if tenths { out += String(format: ".%d", Int((s - Double(total)) * 10)) }
    return (neg ? "\u{2212}" : "") + out
}

func dbString(_ v: Double?, unit: String) -> String {
    guard let v, v > -150 else { return "—" }
    return String(format: "%@%.1f %@", v < 0 ? "\u{2212}" : "", abs(v), unit)
}

func rateString(_ rate: Double) -> String {
    let k = rate / 1000
    return k == k.rounded() ? String(format: "%.0f kHz", k) : String(format: "%.1f kHz", k)
}

// MARK: - File kinds
enum MediaKind {
    static let audio: Set<String> = ["wav", "wave", "aif", "aiff", "aifc", "caf", "flac", "mp3", "m4a", "aac", "m4b", "mp2", "ogg", "oga",
                                     "opus", "wma", "ape", "wv", "mka", "dsf", "dff", "ac3", "dts", "amr", "tta", "tak", "mpc", "spx", "au", "snd"]
    static let video: Set<String> = ["mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "flv", "ts", "mts", "m2ts", "mpg", "mpeg", "3gp", "ogv", "vob"]
    /// containers AVPlayer shows without help
    static let nativeVideo: Set<String> = ["mp4", "m4v", "mov"]
    static func isAudio(_ url: URL) -> Bool { audio.contains(url.pathExtension.lowercased()) }
    static func isVideo(_ url: URL) -> Bool { video.contains(url.pathExtension.lowercased()) }
    static func isMedia(_ url: URL) -> Bool { isAudio(url) || isVideo(url) }
}

/// Files of a list of files and folders, in name order (folders are walked when `recursive`).
func mediaFiles(in urls: [URL], recursive: Bool, audio: Bool = true, video: Bool = true) -> [URL] {
    var out: [URL] = []
    let fm = FileManager.default
    func accept(_ u: URL) -> Bool { (audio && MediaKind.isAudio(u)) || (video && MediaKind.isVideo(u)) }
    for u in urls {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
        if isDir.boolValue {
            var found: [URL] = []
            if recursive {
                if let e = fm.enumerator(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                    for case let f as URL in e where accept(f) { found.append(f) }
                }
            } else if let items = try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                found = items.filter(accept)
            }
            out.append(contentsOf: found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
        } else if accept(u) || MediaKind.isMedia(u) {
            out.append(u)
        }
    }
    return out
}

// MARK: - Glass
struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.state = .active
        v.material = material
        v.blendingMode = blending
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
    }
}

struct GlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    @AppStorage(K.glass) private var glass = 1
    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    switch glass {
                    case 0: shape.fill(.ultraThinMaterial)
                    case 2: shape.fill(.regularMaterial)
                    default: shape.fill(.thinMaterial)
                    }
                    shape.fill(Color.white.opacity(0.04))
                }
                .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
            }
            .overlay { shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 1) }
    }
}

extension View {
    func glass<S: InsettableShape>(_ shape: S) -> some View { modifier(GlassModifier(shape: shape)) }
    func glassCapsule() -> some View { glass(Capsule()) }
    func glassRound(_ r: CGFloat = 18) -> some View { glass(RoundedRectangle(cornerRadius: r, style: .continuous)) }
}

/// Round glass button with an SF Symbol.
struct GlassIconButton: View {
    let symbol: String
    var help: String = ""
    var active = false
    let action: () -> Void
    @EnvironmentObject var player: PlayerController
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? player.accent : Color.primary.opacity(0.88))
                .frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glass(Circle())
        .help(help)
    }
}

extension NSImage {
    func resized(max side: CGFloat) -> NSImage {
        let s = size
        guard s.width > side || s.height > side, s.width > 0, s.height > 0 else { return self }
        let k = side / max(s.width, s.height)
        let n = NSSize(width: s.width * k, height: s.height * k)
        let img = NSImage(size: n)
        img.lockFocus()
        draw(in: NSRect(origin: .zero, size: n), from: .zero, operation: .copy, fraction: 1)
        img.unlockFocus()
        return img
    }
}
