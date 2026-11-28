import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?
    private var themeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyTheme()
        themeObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.applyTheme()
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            return self.handleKey(e)
        }
        Updater.shared.checkOnLaunch()
    }

    private var lastTheme = -1
    private func applyTheme() {
        let t = UserDefaults.standard.integer(forKey: K.theme)
        guard t != lastTheme else { return }
        lastTheme = t
        switch t {
        case 0: NSApp.appearance = NSAppearance(named: .darkAqua)
        case 1: NSApp.appearance = NSAppearance(named: .aqua)
        default: NSApp.appearance = nil
        }
    }

    private func handleKey(_ e: NSEvent) -> NSEvent? {
        let store = ShortcutStore.shared
        if let action = store.recording {
            // Settings > Shortcuts is waiting for a key
            if e.keyCode == 53 { store.recording = nil; return nil }                       // Esc cancels
            if e.keyCode == 51 { store.set(nil, for: action); store.recording = nil; return nil }   // Delete clears
            store.set(KeyCombo(event: e), for: action)
            store.recording = nil
            return nil
        }
        // typing: leave the keys to the text field
        if let r = e.window?.firstResponder, r is NSText { return e }
        // single-key shortcuts belong to the player's own windows only (not Settings, open panels, sheets, alerts)
        guard let w = e.window, w === MainWindow.shared.window || w is MiniPanel else { return e }
        if w.attachedSheet != nil { return e }
        if e.keyCode == 48, PlayerController.shared.bTrack == nil { return e }      // Tab moves focus unless an A/B comparison is on
        guard let action = store.action(for: e) else { return e }
        PlayerController.shared.perform(action)
        return nil
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        PlayerController.shared.add(urls: urls, play: true)
        if !MiniPanelController.shared.isVisible { MainWindow.shared.show() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainWindow.shared.show() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        let p = PlayerController.shared
        p.saveNow()
        p.video.unload()
        p.engine.stop()
    }
}

@main
struct MaxPlayerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var player = PlayerController.shared
    @StateObject private var ui = UIState.shared
    @StateObject private var shortcuts = ShortcutStore.shared

    var body: some Scene {
        Window("Max Player", id: "main") {
            MainView()
                .environmentObject(player)
                .environmentObject(player.clock)
                .environmentObject(ui)
                .environmentObject(shortcuts)
                .frame(minWidth: 780, minHeight: 540)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1000, height: 660)
        .commands { PlayerCommands(player: player, ui: ui) }

        Settings {
            SettingsView()
                .environmentObject(player)
                .environmentObject(player.clock)
                .environmentObject(ui)
                .environmentObject(shortcuts)
        }
    }
}

struct PlayerCommands: Commands {
    @ObservedObject var player: PlayerController
    @ObservedObject var ui: UIState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open…") { player.openPanel() }.keyboardShortcut("o", modifiers: .command)
            Button("New Playlist") { player.newPlaylist() }.keyboardShortcut("n", modifiers: .command)
            Button("New Playlist from a Watched Folder…") {
                if let f = chooseFolder() { player.newPlaylist((f as NSString).lastPathComponent, watching: f) }
            }
            Divider()
            Button("Edit Tags…") { if let c = player.current { ui.sheet = .tags(c) } }
                .keyboardShortcut("i", modifiers: .command).disabled(player.current == nil)
            Button("Convert…") {
                let sel = player.visibleTracks.filter { player.selection.contains($0.id) }
                let tracks = sel.isEmpty ? (player.current.map { [$0] } ?? []) : sel
                if !tracks.isEmpty { ui.sheet = .converter(tracks) }
            }
            .keyboardShortcut("e", modifiers: .command)
            Button("Show in Finder") { if let c = player.current { player.reveal(c) } }
                .keyboardShortcut("r", modifiers: .command).disabled(player.current == nil)
        }
        CommandMenu("Playback") {
            Button(player.isPlaying ? "Pause" : "Play") { player.togglePlay() }
            Button("Stop") { player.stop() }
            Button("Next") { player.next() }
            Button("Previous") { player.previous() }
            Divider()
            Toggle("Shuffle", isOn: Binding(get: { player.shuffle }, set: { _ in player.toggleShuffle() }))
            Picker("Repeat", selection: Binding(get: { player.repeatMode }, set: { player.repeatMode = $0; player.invalidateNext(); player.prepareNext() })) {
                Text("Off").tag(0); Text("Playlist").tag(1); Text("This Track").tag(2)
            }
            Toggle("Stop After the Current Track", isOn: Binding(get: { player.stopAfterCurrent }, set: { player.stopAfterCurrent = $0; player.invalidateNext(); player.prepareNext() }))
            Menu("Sleep Timer") {
                ForEach([15, 30, 45, 60, 90, 120], id: \.self) { m in Button("\(m) minutes") { player.setSleep(minutes: m) } }
                Divider()
                Button("Off") { player.setSleep(minutes: nil) }
            }
        }
        CommandMenu("Tools") {
          Group {
            Button("Set Loop Start (A)") { player.setLoopStart() }
            Button("Set Loop End (B)") { player.setLoopEnd() }
            Button(player.loopOn ? "Turn Loop Off" : "Turn Loop On") { player.toggleLoop() }
            Button("Clear Loop") { player.clearLoop() }
            Button("Export Loop as WAV…") { player.exportLoop(bits: 24) }
          }
          Group {
            Divider()
            Button("Add Marker") { player.addMarker() }
            Button("Next Marker") { player.jumpMarker(forward: true) }
            Button("Previous Marker") { player.jumpMarker(forward: false) }
          }
          Group {
            Divider()
            Button("Switch A / B") { player.toggleAB() }
            Button("End A/B Comparison") { player.clearB() }.disabled(player.bTrack == nil)
            Picker("Monitor", selection: Binding(get: { player.monitor }, set: { player.setMonitor($0) })) {
                Text("Stereo").tag(0); Text("Mono").tag(1); Text("Left").tag(2); Text("Right").tag(3); Text("Side").tag(4)
            }
          }
        }
        CommandGroup(after: .toolbar) {
            Button("Mini Player") { MiniPanelController.shared.toggle() }
            Button("Show Main Window") { openWindow(id: "main"); MainWindow.shared.show() }.keyboardShortcut("0", modifiers: .command)
        }
        CommandGroup(replacing: .help) {
            Button("Max Player on GitHub") { if let u = URL(string: "https://github.com/\(updateRepo)") { NSWorkspace.shared.open(u) } }
            Button("Check for Updates…") { Updater.shared.check(manual: true) }
        }
    }
}
