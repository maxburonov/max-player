import AppKit
import SwiftUI

struct KeyCombo: Codable, Hashable {
    var keyCode: UInt16
    var mods: UInt          // NSEvent.ModifierFlags raw value, only command/option/control/shift
    var label: String

    static let mask: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    var display: String {
        let f = NSEvent.ModifierFlags(rawValue: mods)
        var s = ""
        if f.contains(.control) { s += "⌃" }
        if f.contains(.option) { s += "⌥" }
        if f.contains(.shift) { s += "⇧" }
        if f.contains(.command) { s += "⌘" }
        return s + label
    }
    static func label(for e: NSEvent) -> String {
        switch e.keyCode {
        case 49: return "Space"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 48: return "Tab"
        case 36: return "Return"
        case 53: return "Esc"
        case 51: return "Delete"
        default: return (e.charactersIgnoringModifiers ?? "?").uppercased()
        }
    }
    init(_ keyCode: UInt16, _ label: String, _ mods: NSEvent.ModifierFlags = []) {
        self.keyCode = keyCode; self.label = label; self.mods = mods.rawValue
    }
    init(event e: NSEvent) {
        keyCode = e.keyCode
        mods = e.modifierFlags.intersection(KeyCombo.mask).rawValue
        label = KeyCombo.label(for: e)
    }
}

enum PlayerAction: String, CaseIterable, Identifiable {
    case playPause, stop, next, previous, seekBack, seekForward, volumeUp, volumeDown
    case loopStart, loopEnd, toggleLoop, clearLoop, addMarker, nextMarker, previousMarker
    case abSwitch, speedUp, speedDown, speedReset, monoToggle, miniPlayer, fullScreen
    case snapshot, frameBack, frameForward
    var id: String { rawValue }

    var title: String {
        switch self {
        case .playPause: return "Play / Pause"
        case .stop: return "Stop"
        case .next: return "Next track"
        case .previous: return "Previous track"
        case .seekBack: return "Seek back"
        case .seekForward: return "Seek forward"
        case .volumeUp: return "Volume up"
        case .volumeDown: return "Volume down"
        case .loopStart: return "Set loop start (A)"
        case .loopEnd: return "Set loop end (B)"
        case .toggleLoop: return "Loop on / off"
        case .clearLoop: return "Clear loop"
        case .addMarker: return "Add marker"
        case .nextMarker: return "Next marker"
        case .previousMarker: return "Previous marker"
        case .abSwitch: return "Switch A / B"
        case .speedUp: return "Speed up"
        case .speedDown: return "Speed down"
        case .speedReset: return "Normal speed"
        case .monoToggle: return "Mono on / off"
        case .miniPlayer: return "Mini player"
        case .fullScreen: return "Full screen"
        case .snapshot: return "Video snapshot"
        case .frameBack: return "Previous video frame"
        case .frameForward: return "Next video frame"
        }
    }

    var defaultCombo: KeyCombo? {
        switch self {
        case .playPause: return KeyCombo(49, "Space")
        case .stop: return KeyCombo(47, ".", .command)
        case .next: return KeyCombo(124, "→", .command)
        case .previous: return KeyCombo(123, "←", .command)
        case .seekBack: return KeyCombo(123, "←")
        case .seekForward: return KeyCombo(124, "→")
        case .volumeUp: return KeyCombo(126, "↑", .command)
        case .volumeDown: return KeyCombo(125, "↓", .command)
        case .loopStart: return KeyCombo(33, "[")
        case .loopEnd: return KeyCombo(30, "]")
        case .toggleLoop: return KeyCombo(37, "L")
        case .clearLoop: return KeyCombo(37, "L", .shift)
        case .addMarker: return KeyCombo(46, "M")
        case .nextMarker: return KeyCombo(124, "→", .option)
        case .previousMarker: return KeyCombo(123, "←", .option)
        case .abSwitch: return KeyCombo(48, "Tab")
        case .speedUp: return KeyCombo(24, "=")
        case .speedDown: return KeyCombo(27, "-")
        case .speedReset: return KeyCombo(29, "0")
        case .monoToggle: return KeyCombo(18, "1")
        case .miniPlayer: return KeyCombo(46, "M", [.command, .option])
        case .fullScreen: return KeyCombo(3, "F")
        case .snapshot: return KeyCombo(1, "S")
        case .frameBack: return KeyCombo(43, ",")
        case .frameForward: return KeyCombo(47, ".")
        }
    }
}

final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()
    @Published var map: [String: KeyCombo] = [:]
    @Published var recording: PlayerAction?

    init() { load() }

    private func load() {
        var m: [String: KeyCombo] = [:]
        for a in PlayerAction.allCases { if let c = a.defaultCombo { m[a.rawValue] = c } }
        if let d = UserDefaults.standard.data(forKey: K.shortcuts), let saved = try? JSONDecoder().decode([String: KeyCombo?].self, from: d) {
            for (k, v) in saved { if let v { m[k] = v } else { m[k] = nil } }
        }
        map = m
    }
    private func save() {
        var out: [String: KeyCombo?] = [:]
        for a in PlayerAction.allCases { out[a.rawValue] = map[a.rawValue] }
        if let d = try? JSONEncoder().encode(out) { UserDefaults.standard.set(d, forKey: K.shortcuts) }
    }
    func set(_ combo: KeyCombo?, for action: PlayerAction) {
        if let combo {
            // one key, one action
            for (k, v) in map where v.keyCode == combo.keyCode && v.mods == combo.mods && k != action.rawValue { map[k] = nil }
            map[action.rawValue] = combo
        } else { map[action.rawValue] = nil }
        save()
    }
    func reset() {
        UserDefaults.standard.removeObject(forKey: K.shortcuts)
        load()
    }
    func action(for e: NSEvent) -> PlayerAction? {
        let mods = e.modifierFlags.intersection(KeyCombo.mask).rawValue
        for (k, v) in map where v.keyCode == e.keyCode && v.mods == mods { return PlayerAction(rawValue: k) }
        return nil
    }
}

extension PlayerController {
    func perform(_ action: PlayerAction) {
        let step = max(1, prefs.double(forKey: K.seekStep))
        let speedStep = Double(max(1, prefs.integer(forKey: K.speedStep))) / 100
        switch action {
        case .playPause: togglePlay()
        case .stop: stop()
        case .next: next()
        case .previous: previous()
        case .seekBack: seek(by: -step)
        case .seekForward: seek(by: step)
        case .volumeUp: setVolume(volume + 0.05)
        case .volumeDown: setVolume(volume - 0.05)
        case .loopStart: setLoopStart()
        case .loopEnd: setLoopEnd()
        case .toggleLoop: toggleLoop()
        case .clearLoop: clearLoop()
        case .addMarker: addMarker()
        case .nextMarker: jumpMarker(forward: true)
        case .previousMarker: jumpMarker(forward: false)
        case .abSwitch: toggleAB()
        case .speedUp: setSpeed(speed + speedStep)
        case .speedDown: setSpeed(speed - speedStep)
        case .speedReset: setSpeed(1); setSemitones(0)
        case .monoToggle: setMonitor(monitor == 1 ? 0 : 1)
        case .miniPlayer: MiniPanelController.shared.toggle()
        case .fullScreen: MainWindow.shared.window?.toggleFullScreen(nil)
        case .snapshot: saveSnapshot()
        case .frameBack: if isVideo, videoReady { isPlaying = false; video.step(-1) }
        case .frameForward: if isVideo, videoReady { isPlaying = false; video.step(1) }
        }
    }
}
