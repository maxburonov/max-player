import SwiftUI
import AppKit
import MaxCore

/// The audio window: a compact "now playing" card (cover, title, waveform, controls).
/// The playlist takes the place of the cover while the list button is on.
struct CompactAudioView: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var ui: UIState
    @AppStorage(K.showLoudness) private var showLoudness = true
    @LocalState private var showColors = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if ui.showList {
                    PlaylistView(compact: true).padding(.horizontal, 8)
                } else {
                    nowPlaying
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 12) {
                if player.bTrack != nil { ABBox() }
                HStack(alignment: .center, spacing: 10) {
                    WaveformView().frame(height: 64)
                    if player.current != nil { LevelMeter().frame(height: 50) }
                }
                MarkerBar()
                TransportButtons(playSize: 58)
                HStack(spacing: 8) {
                    LoopMenu()
                    SpeedChip()
                    if !player.isVideo { MonitorMenu() }
                    SleepButton()
                    if player.current != nil { colorButton }
                }
                HStack(spacing: 8) {
                    VolumeControl(width: 140)
                    Spacer(minLength: 0)
                    OutputButton(maxWidth: 170)
                }
            }
            .padding(.horizontal, 30)
            .padding(.bottom, 20)
        }
    }

    private var colorButton: some View {
        Button { showColors.toggle() } label: {
            Circle().fill(player.accent).frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                .frame(width: 30, height: 30)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Waveform colour")
        .popover(isPresented: $showColors, arrowEdge: .top) { ColorPicker16().environmentObject(player) }
    }

    private var nowPlaying: some View {
        GeometryReader { g in
            let side = max(120, min(g.size.width - 60, g.size.height - 120, 320))
            VStack(spacing: 4) {
                Spacer(minLength: 0)
                cover(side)
                Text(player.current.map { player.title($0) } ?? "Drop files here or press +")
                    .font(.system(size: 21, weight: .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.top, 16)
                Text(subtitle)
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                facts.padding(.top, 2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 30)
            .frame(width: g.size.width, height: g.size.height)
        }
    }

    private var subtitle: String {
        guard let c = player.current else { return "WAV, AIFF, FLAC, MP3, AAC, OGG, MP4, MOV, MKV and more" }
        let m = player.meta[c.path]
        let parts = [m?.artist, m?.album].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? c.url.deletingLastPathComponent().lastPathComponent : parts.joined(separator: " — ")
    }

    private func cover(_ side: CGFloat) -> some View {
        ZStack {
            if let img = player.artwork {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [player.accent.opacity(0.55), player.accent, player.accent.opacity(0.55)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                ForEach(1..<15, id: \.self) { i in
                    Circle().strokeBorder(Color.black.opacity(0.07), lineWidth: 1)
                        .frame(width: CGFloat(i) * side * 0.09, height: CGFloat(i) * side * 0.09)
                        .offset(x: side * 0.12, y: -side * 0.06)
                }
                Circle().fill(Color.black.opacity(0.75)).frame(width: side * 0.1, height: side * 0.1)
                    .overlay(Circle().strokeBorder(.white.opacity(0.75), lineWidth: side * 0.012))
                    .offset(x: side * 0.12, y: -side * 0.06)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.075, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: side * 0.075, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .shadow(color: player.accent.opacity(0.4), radius: 22, y: 12)
    }

    @ViewBuilder private var facts: some View {
        if let c = player.current {
            let m = player.meta[c.path]
            HStack(spacing: 6) {
                Text(player.formatLine)
                if showLoudness, let l = m?.lufs, l > -150 {
                    Text("·")
                    Text(dbString(l, unit: "LUFS")).foregroundStyle(player.accent).fontWeight(.semibold)
                    if let tp = m?.truePeak {
                        Text("·")
                        Text(dbString(tp, unit: "dBTP")).foregroundStyle(tp > -0.1 ? Color.red : Color.secondary)
                    }
                }
                if let n = m?.clips?.count, n > 0 {
                    Text("·"); Text("\(n / 2) clipped").foregroundStyle(.red)
                }
                if player.decoding { ProgressView().controlSize(.mini).padding(.leading, 4) }
            }
            .font(.system(size: 12))
            .foregroundStyle(.tertiary)
            .lineLimit(1)
        }
    }
}

/// A/B comparison: switch between this file and the B file, optionally with matched loudness.
struct ABBox: View {
    @EnvironmentObject var player: PlayerController

    var body: some View {
        HStack(spacing: 8) {
            Button { player.toggleAB() } label: {
                HStack(spacing: 0) {
                    Text("A").frame(width: 30, height: 26).background(player.bActive ? Color.clear : player.accent).foregroundStyle(player.bActive ? Color.secondary : Color.white)
                    Text("B").frame(width: 30, height: 26).background(player.bActive ? player.accent : Color.clear).foregroundStyle(player.bActive ? Color.white : Color.secondary)
                }
                .font(.system(size: 12, weight: .bold))
                .clipShape(Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Switch between A (this file) and B (Tab)")
            VStack(alignment: .leading, spacing: 1) {
                Text(player.bTrack.map { "B: \(player.title($0))" } ?? "").font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                Toggle(isOn: Binding(get: { player.gainMatch }, set: { player.gainMatch = $0; player.applyGainMatch() })) {
                    Text(player.gainMatch && !player.gainMatchText.isEmpty ? "Gain match (\(player.gainMatchText))" : "Gain match")
                }
                .toggleStyle(.checkbox).controlSize(.small).font(.system(size: 11))
            }
            .frame(maxWidth: 190, alignment: .leading)
            Spacer(minLength: 0)
            Button { player.clearB() } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary).help("End the comparison")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .glassRound(16)
    }
}
