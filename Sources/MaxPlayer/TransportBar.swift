import SwiftUI
import AppKit

/// The floating glass controls.
struct TransportBar: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var ui: UIState
    @Environment(\.openSettings) private var openSettings
    var embedded = false                    // inside the video panel: no glass of its own
    @LocalState private var showSpeed = false
    @LocalState private var showSleep = false

    var body: some View {
        let row = HStack(spacing: 4) {
          Group {
            icon("shuffle", active: player.shuffle, help: "Shuffle") { player.toggleShuffle() }
            icon("backward.fill", help: "Previous") { player.previous() }
            Button { player.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(.white))
                    .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            .opacity(player.loading ? 0.5 : 1)
            icon("forward.fill", help: "Next") { player.next() }
            icon(player.repeatMode == 2 ? "repeat.1" : "repeat", active: player.repeatMode != 0,
                 help: player.repeatMode == 0 ? "Repeat: off" : player.repeatMode == 1 ? "Repeat: playlist" : "Repeat: this track") { player.cycleRepeat() }
          }
          Group {
            divider
            loopMenu
            Button { showSpeed.toggle() } label: {
                chip(speedLabel, active: player.speed != 1 || player.semitones != 0)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showSpeed, arrowEdge: .top) { SpeedPopover().environmentObject(player) }
            if !player.isVideo { monitorMenu }
          }
          Group {
            divider
            Image(systemName: player.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 12.5)).foregroundStyle(.secondary).frame(width: 22)
            Slider(value: Binding(get: { player.volume }, set: { player.setVolume($0) }), in: 0...1)
                .controlSize(.small)
                .frame(width: 86)
            Button { showSleep.toggle() } label: {
                Image(systemName: player.sleepUntil != nil || player.stopAfterCurrent ? "moon.fill" : "moon")
                    .font(.system(size: 12.5))
                    .foregroundStyle(player.sleepUntil != nil || player.stopAfterCurrent ? player.accent : Color.secondary)
                    .frame(width: 30, height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Sleep timer")
            .popover(isPresented: $showSleep, arrowEdge: .top) { SleepPopover().environmentObject(player) }
            if !player.isVideo {
                Button { ui.pane = .output; openSettings() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "hifispeaker")
                        Text(outputLabel).lineLimit(1)
                    }
                    .font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: 150).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Audio output").padding(.trailing, 6)
            }
          }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: embedded ? 50 : 60)
        .fixedSize()
        if embedded { row } else { row.glassCapsule() }
    }

    private var outputLabel: String {
        _ = player.prefsVersion
        let name = player.engine.deviceName
        let rate = player.engine.deviceRate
        if name.isEmpty { return "Output" }
        return rate > 0 ? "\(name) · \(rateString(rate))" : name
    }
    private var speedLabel: String {
        var s = String(format: "%.2g×", player.speed)
        if player.speed == player.speed.rounded() { s = String(format: "%.1f×", player.speed) }
        if player.semitones != 0 { s += String(format: " %+.0f st", player.semitones) }
        return s
    }
    private var divider: some View { Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 26).padding(.horizontal, 7) }

    private func icon(_ name: String, active: Bool = false, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(active ? player.accent : Color.primary.opacity(0.9))
                .frame(width: 34, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
    private func chip(_ text: String, active: Bool) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(active ? player.accent : Color.primary)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Capsule().fill(Color.primary.opacity(0.1)))
            .contentShape(Capsule())
    }

    private var loopMenu: some View {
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
        } label: { chip("A–B", active: player.loopOn) }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Loop and markers")
    }

    private var monitorMenu: some View {
        let names = ["Stereo", "Mono", "Left", "Right", "Side"]
        return Menu {
            ForEach(0..<5, id: \.self) { i in
                Button { player.setMonitor(i) } label: {
                    if player.monitor == i { Label(names[i], systemImage: "checkmark") } else { Text(names[i]) }
                }
            }
        } label: { chip(names[max(0, min(4, player.monitor))], active: player.monitor != 0) }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("What you hear: stereo, mono sum, one channel, or the side signal")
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
            Toggle("Keep the pitch when the speed changes", isOn: Binding(get: { keepPitch }, set: { keepPitch = $0; player.applySpeed() }))
                .toggleStyle(.checkbox)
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
            Toggle("Stop after the current track", isOn: Binding(get: { player.stopAfterCurrent }, set: { player.stopAfterCurrent = $0; player.invalidateNext(); player.prepareNext() }))
                .toggleStyle(.checkbox)
            Button("Turn Off") { player.setSleep(minutes: nil); player.stopAfterCurrent = false }.controlSize(.small)
                .disabled(player.sleepUntil == nil && !player.stopAfterCurrent)
        }
        .font(.system(size: 12.5))
        .padding(16)
        .frame(width: 330)
    }
}
