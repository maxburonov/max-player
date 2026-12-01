import SwiftUI
import AppKit

// MARK: - Pieces the two control bars share (the wide bar of the video window and the compact one of the audio window)

/// Small rounded label used by the A–B, speed and monitor controls.
struct ControlChip: View {
    @EnvironmentObject var player: PlayerController
    let text: String
    var active = false
    var body: some View {
        Text(text)
            .font(.system(size: 12.5, weight: .bold))
            .foregroundStyle(active ? Color.white : Color.primary)
            .padding(.horizontal, 13)
            .frame(height: 28)
            .background(Capsule().fill(active ? player.accent : Color.primary.opacity(0.12)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
            .shadow(color: active ? player.accent.opacity(0.45) : .clear, radius: 6, y: 1)
            .contentShape(Capsule())
    }
}

/// A round symbol button of the control bars.
struct ControlIcon: View {
    @EnvironmentObject var player: PlayerController
    let name: String
    var active = false
    var help = ""
    var size: CGFloat = 13.5
    var dim = false                         // a secondary button: quieter than the main ones
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(active ? player.accent : Color.primary.opacity(dim ? 0.55 : 1))
                .frame(width: size + 20, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// The big round play / pause button.
struct PlayButton: View {
    @EnvironmentObject var player: PlayerController
    var diameter: CGFloat = 44
    var glow = false                        // a ring and a soft light in the track colour
    var bare = false                        // no disc: a big plain glyph with a soft light in the track colour
    var body: some View {
        if bare { bareButton } else { discButton }
    }
    private var bareButton: some View {
        Button { player.togglePlay() } label: {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: diameter * 0.72, weight: .bold))
                .foregroundStyle(Color.primary)
                .shadow(color: player.accent.opacity(0.6), radius: 12)
                .frame(width: diameter, height: diameter)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(player.loading ? 0.5 : 1)
    }
    private var discButton: some View {
        Button { player.togglePlay() } label: {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: diameter * 0.39, weight: .bold))
                .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(Color.primary))
                .overlay(Circle().strokeBorder(player.accent.opacity(glow ? 0.34 : 0), lineWidth: 5).padding(-5))
                .shadow(color: glow ? player.accent.opacity(0.55) : .black.opacity(0.28), radius: glow ? 14 : 6, y: glow ? 0 : 3)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(player.loading ? 0.5 : 1)
    }
}

struct LoopMenu: View {
    @EnvironmentObject var player: PlayerController
    var body: some View {
        Menu {
            Button("Set Start Here (A)") { player.setLoopStart() }
            Button("Set End Here (B)") { player.setLoopEnd() }
            Button(player.loopOn ? "Turn Loop Off" : "Turn Loop On") { player.toggleLoop() }.disabled(player.loopA == nil || player.loopB == nil)
            Button("Clear Loop") { player.clearLoop() }.disabled(player.loopA == nil && player.loopB == nil)
            Divider()
            Button("Add Marker Here") { player.addMarker() }
            if !player.isVideo {
                Divider()
                Button("Export Loop as WAV 16-bit…") { player.exportLoop(bits: 16) }.disabled(player.loopB == nil)
                Button("Export Loop as WAV 24-bit…") { player.exportLoop(bits: 24) }.disabled(player.loopB == nil)
                Button("Export Loop as WAV 32-bit float…") { player.exportLoop(bits: 32) }.disabled(player.loopB == nil)
            }
        } label: { ControlChip(text: "A–B", active: player.loopOn) }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Loop and markers")
    }
}

struct SpeedChip: View {
    @EnvironmentObject var player: PlayerController
    @LocalState private var showSpeed = false
    var body: some View {
        Button { showSpeed.toggle() } label: { ControlChip(text: speedLabel, active: player.speed != 1 || player.semitones != 0) }
            .buttonStyle(.plain)
            .popover(isPresented: $showSpeed, arrowEdge: .top) { SpeedPopover().environmentObject(player) }
    }
    private var speedLabel: String {
        var s = String(format: "%.2g×", player.speed)
        if player.speed == player.speed.rounded() { s = String(format: "%.1f×", player.speed) }
        if player.semitones != 0 { s += String(format: " %+.0f st", player.semitones) }
        return s
    }
}

struct MonitorMenu: View {
    @EnvironmentObject var player: PlayerController
    var body: some View {
        let names = ["Stereo", "Mono", "Left", "Right", "Side"]
        Menu {
            ForEach(0..<5, id: \.self) { i in
                Button { player.setMonitor(i) } label: {
                    if player.monitor == i { Label(names[i], systemImage: "checkmark") } else { Text(names[i]) }
                }
            }
        } label: { ControlChip(text: names[max(0, min(4, player.monitor))], active: player.monitor != 0) }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("What you hear: stereo, mono sum, one channel, or the side signal")
    }
}

struct SleepButton: View {
    @EnvironmentObject var player: PlayerController
    @LocalState private var showSleep = false
    var body: some View {
        let on = player.sleepUntil != nil || player.stopAfterCurrent
        Button { showSleep.toggle() } label: {
            Image(systemName: on ? "moon.fill" : "moon")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(on ? player.accent : Color.primary.opacity(0.85))
                .frame(width: 38, height: 28)
                .background(Capsule().fill(on ? player.accent.opacity(0.22) : Color.primary.opacity(0.12)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).help("Sleep timer")
        .popover(isPresented: $showSleep, arrowEdge: .top) { SleepPopover().environmentObject(player) }
    }
}

struct VolumeControl: View {
    @EnvironmentObject var player: PlayerController
    var width: CGFloat? = 86
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: player.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.85)).frame(width: 24)
            AccentSlider(value: Binding(get: { player.volume }, set: { player.setVolume($0) }), color: player.accent)
                .frame(width: width)
                .frame(maxWidth: width == nil ? .infinity : nil)
        }
    }
}

/// A thick slider with the track colour in the filled part and a white knob.
struct AccentSlider: View {
    @Binding var value: Double
    var color: Color
    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width)
            let x = CGFloat(min(1, max(0, value))) * w
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.22)).frame(height: 6)
                Capsule().fill(color).frame(width: x, height: 6)
                    .shadow(color: color.opacity(0.6), radius: 5)
                Circle().fill(Color.white).frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                    .offset(x: x - 9)
            }
            .frame(height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in value = Double(min(1, max(0, v.location.x / w))) })
        }
        .frame(height: 22)
    }
}

/// A chunky capsule volume control: the track colour fills it from the left, the speaker sits inside.
struct VolumePill: View {
    @EnvironmentObject var player: PlayerController
    var width: CGFloat = 150
    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width)
            let x = CGFloat(min(1, max(0, player.volume))) * w
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.16))
                Rectangle().fill(player.accent).frame(width: x)
                    .shadow(color: player.accent.opacity(0.5), radius: 6)
                Image(systemName: player.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.white).padding(.leading, 11)
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in player.setVolume(Double(min(1, max(0, v.location.x / w)))) })
        }
        .frame(width: width, height: 28)
        .help("Volume")
    }
}

struct OutputButton: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var ui: UIState
    @Environment(\.openSettings) private var openSettings
    var maxWidth: CGFloat = 150
    var body: some View {
        Button { ui.pane = .output; openSettings() } label: {
            HStack(spacing: 5) {
                Image(systemName: "hifispeaker")
                Text(label).lineLimit(1)
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.primary.opacity(0.55)).frame(maxWidth: maxWidth).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Audio output")
    }
    private var label: String {
        _ = player.prefsVersion
        let name = player.engine.deviceName
        let rate = player.engine.deviceRate
        if name.isEmpty { return "Output" }
        return rate > 0 ? "\(name) · \(rateString(rate))" : name
    }
}

/// The five transport buttons: shuffle, previous, play, next, repeat.
struct TransportButtons: View {
    @EnvironmentObject var player: PlayerController
    var playSize: CGFloat = 44
    var spacing: CGFloat = 0
    var iconSize: CGFloat = 14.5
    var glow = false
    var bare = false                        // big glyphs without a disc: play is the loudest, shuffle and repeat the quietest
    var body: some View {
        HStack(spacing: spacing) {
            ControlIcon(name: "shuffle", active: player.shuffle, help: "Shuffle", size: iconSize, dim: bare) { player.toggleShuffle() }
            ControlIcon(name: "backward.fill", help: "Previous", size: bare ? iconSize + 9 : iconSize + 3) { player.previous() }
            PlayButton(diameter: playSize, glow: glow, bare: bare).padding(.horizontal, bare ? 4 : (glow ? 8 : 4))
            ControlIcon(name: "forward.fill", help: "Next", size: bare ? iconSize + 9 : iconSize + 3) { player.next() }
            ControlIcon(name: player.repeatMode == 2 ? "repeat.1" : "repeat", active: player.repeatMode != 0,
                        help: player.repeatMode == 0 ? "Repeat: off" : player.repeatMode == 1 ? "Repeat: playlist" : "Repeat: this track", size: iconSize, dim: bare) { player.cycleRepeat() }
        }
    }
}

/// The wide floating glass controls (video window).
struct TransportBar: View {
    @EnvironmentObject var player: PlayerController
    var embedded = false                    // inside the video panel: no glass of its own

    var body: some View {
        let row = HStack(spacing: 4) {
            TransportButtons()
            divider
            LoopMenu()
            SpeedChip()
            if !player.isVideo { MonitorMenu() }
            divider
            VolumeControl()
            SleepButton()
            if !player.isVideo { OutputButton().padding(.trailing, 6) }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: embedded ? 50 : 60)
        .fixedSize()
        if embedded { row } else { row.glassCapsule() }
    }

    private var divider: some View { Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 26).padding(.horizontal, 7) }
}

/// A check box drawn by us (the system one did not show up in the popovers).
struct CheckRow: View {
    @EnvironmentObject var player: PlayerController
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15))
                    .foregroundStyle(isOn ? player.accent : Color.secondary)
                Text(title)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SpeedPopover: View {
    @EnvironmentObject var player: PlayerController
    @AppStorage(K.keepPitch) private var keepPitch = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text("Speed").fontWeight(.semibold); Spacer(); Text(String(format: "%.0f%%", player.speed * 100)).monospacedDigit() }
            Slider(value: Binding(get: { player.speed }, set: { player.setSpeed($0) }), in: 0.5...2.0)
            HStack(spacing: 6) {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { v in
                    Button(String(format: "%g×", v)) { player.setSpeed(v) }.controlSize(.small)
                }
            }
            CheckRow(title: "Keep the pitch when the speed changes", isOn: Binding(get: { keepPitch }, set: { keepPitch = $0; prefs.set($0, forKey: K.keepPitch); player.applySpeed() }))
            if !player.isVideo {
                Divider()
                HStack { Text("Pitch").fontWeight(.semibold); Spacer(); Text(String(format: "%+.0f semitones", player.semitones)).monospacedDigit() }
                Slider(value: Binding(get: { player.semitones }, set: { player.setSemitones($0.rounded()) }), in: -12...12, step: 1)
            }
            Button("Reset") { player.setSpeed(1); player.setSemitones(0) }.controlSize(.small)
        }
        .font(.system(size: 12.5))
        .padding(16)
        .frame(width: 300)
    }
}

struct SleepPopover: View {
    @EnvironmentObject var player: PlayerController
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sleep timer").fontWeight(.semibold)
            if let until = player.sleepUntil {
                Text("Playback pauses at \(until.formatted(date: .omitted, time: .shortened)).").foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                ForEach([15, 30, 45, 60, 90], id: \.self) { m in
                    Button("\(m) min") { player.setSleep(minutes: m) }.controlSize(.small)
                }
            }
            CheckRow(title: "Stop after the current track", isOn: Binding(get: { player.stopAfterCurrent }, set: { player.stopAfterCurrent = $0; player.invalidateNext(); player.prepareNext() }))
            Button("Turn Off") { player.setSleep(minutes: nil); player.stopAfterCurrent = false }.controlSize(.small)
                .disabled(player.sleepUntil == nil && !player.stopAfterCurrent)
        }
        .font(.system(size: 12.5))
        .padding(16)
        .frame(width: 330)
    }
}
