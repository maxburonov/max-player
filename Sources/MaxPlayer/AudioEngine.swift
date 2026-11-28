import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import MaxCore

// MARK: - Core Audio devices

struct OutputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
}

enum AudioDevices {
    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func outputs() -> [OutputDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in outputChannels(id) > 0 ? OutputDevice(id: id, name: name(id)) : nil }
    }

    static func defaultOutput() -> AudioDeviceID {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    static func name(_ id: AudioDeviceID) -> String {
        var addr = address(kAudioObjectPropertyName)
        var cf: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let st = withUnsafeMutablePointer(to: &cf) { AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0) }
        return st == noErr ? (cf as String) : "Device \(id)"
    }

    static func outputChannels(_ id: AudioDeviceID) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        var n = 0
        for b in list { n += Int(b.mNumberChannels) }
        return n
    }

    static func sampleRate(_ id: AudioDeviceID) -> Double {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &rate)
        return rate
    }

    static func supportedRates(_ id: AudioDeviceID) -> [AudioValueRange] {
        var addr = address(kAudioDevicePropertyAvailableNominalSampleRates)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ranges) == noErr else { return [] }
        return ranges
    }

    /// Asks the device to run at `rate`; returns true when it does (or already did).
    @discardableResult
    static func setSampleRate(_ id: AudioDeviceID, _ rate: Double) -> Bool {
        if abs(sampleRate(id) - rate) < 0.5 { return true }
        guard supportedRates(id).contains(where: { rate >= $0.mMinimum - 0.5 && rate <= $0.mMaximum + 0.5 }) else { return false }
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var r = Float64(rate)
        guard AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float64>.size), &r) == noErr else { return false }
        // the device needs a moment to switch
        for _ in 0..<40 {
            if abs(sampleRate(id) - rate) < 0.5 { return true }
            usleep(25_000)
        }
        return abs(sampleRate(id) - rate) < 0.5
    }

    /// Exclusive access: no other app can play through the device while it is taken.
    static func setHog(_ id: AudioDeviceID, _ on: Bool) {
        var addr = address(kAudioDevicePropertyHogMode)
        var owner = pid_t(-1)
        var size = UInt32(MemoryLayout<pid_t>.size)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &owner)
        let mine = getpid()
        if on && owner == mine { return }
        if !on && owner != mine { return }
        // setting the property toggles it for the calling process
        var pid = on ? mine : pid_t(-1)
        AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<pid_t>.size), &pid)
    }
}

// MARK: - Equalizer presets

enum EQ {
    static let frequencies: [Float] = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let labels = ["31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    static let presets: [(String, [Float])] = [
        ("Flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ("Bass Boost", [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        ("Bass Cut", [-6, -5, -3, -1, 0, 0, 0, 0, 0, 0]),
        ("Treble Boost", [0, 0, 0, 0, 0, 0, 1, 3, 5, 6]),
        ("Vocal", [-2, -1, 0, 1, 3, 4, 3, 1, 0, -1]),
        ("Loudness", [5, 4, 2, 0, -1, -1, 0, 2, 4, 5]),
        ("Rock", [4, 3, 1, -1, -2, 0, 2, 3, 4, 4]),
        ("Electronic", [5, 4, 1, 0, -2, 1, 1, 2, 4, 5]),
        ("Acoustic", [3, 3, 2, 1, 1, 1, 2, 3, 3, 2]),
        ("Small Speakers", [-8, -4, 2, 3, 1, 0, 1, 2, 2, 1]),
    ]
    static func storedGains() -> [Float] {
        let a = (UserDefaults.standard.array(forKey: K.eqGains) as? [NSNumber])?.map { $0.floatValue } ?? []
        return a.count == 10 ? a : [Float](repeating: 0, count: 10)
    }
}

// MARK: - Engine

/// AVAudioEngine around the MaxCore render: source -> varispeed -> time/pitch -> equalizer -> output.
final class AudioEngine {
    let player: OpaquePointer = mc_player_create()
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let varispeed = AVAudioUnitVarispeed()
    private let timePitch = AVAudioUnitTimePitch()
    private let eq = AVAudioUnitEQ(numberOfBands: 10)
    private(set) var rate: Double = 0
    private(set) var deviceID: AudioDeviceID = 0
    private var hogged: AudioDeviceID = 0
    private var observer: NSObjectProtocol?
    private var restarting = false
    var onError: ((String) -> Void)?

    init() {
        engine.attach(varispeed)
        engine.attach(timePitch)
        engine.attach(eq)
        for (i, band) in eq.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = EQ.frequencies[i]
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = false
        }
        varispeed.bypass = true
        timePitch.bypass = true
        applyEQ()
        // The first touch of outputNode makes the system build its "default device aggregate", and that announces a new
        // audio device to every listener in the process. Once the built-in mpv has started it listens too, and its
        // listener crashed on that announcement (crash report 2026-11-28, MKV first, then a WAV). Doing it here, before
        // mpv exists, keeps the two apart. Skipped without an output device: AVAudioEngine raises an exception then.
        if AudioDevices.defaultOutput() != 0 { _ = engine.outputNode }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.configurationChanged()
        }
        // "System default": follow the system when the default output changes (headphones plugged in ...)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main) { [weak self] _, _ in
            guard let self, self.rate > 0, !self.restarting else { return }
            let chosen = UserDefaults.standard.string(forKey: K.outputDevice) ?? ""
            if chosen.isEmpty, AudioDevices.defaultOutput() != self.deviceID { self.configure(rate: self.rate, force: true) }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        engine.stop()
        if hogged != 0 { AudioDevices.setHog(hogged, false) }
        mc_player_free(player)
    }

    var deviceRate: Double { deviceID != 0 ? AudioDevices.sampleRate(deviceID) : 0 }
    var deviceName: String { deviceID != 0 ? AudioDevices.name(deviceID) : "" }
    var isRunning: Bool { engine.isRunning }

    /// The device chosen in Settings (by name), or the system default.
    private func wantedDevice() -> AudioDeviceID {
        let name = UserDefaults.standard.string(forKey: K.outputDevice) ?? ""
        if !name.isEmpty, let d = AudioDevices.outputs().first(where: { $0.name == name }) { return d.id }
        return AudioDevices.defaultOutput()
    }

    /// (Re)builds the chain for audio at `newRate` and starts the engine. Safe to call again with the same rate.
    func configure(rate newRate: Double, force: Bool = false) {
        let dev = wantedDevice()
        if !force, engine.isRunning, abs(newRate - rate) < 0.5, dev == deviceID { return }
        restarting = true
        defer { restarting = false }
        engine.stop()
        if let s = source { engine.detach(s); source = nil }

        // output device
        if dev != 0, let unit = engine.outputNode.audioUnit {
            var d = dev
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &d, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        if hogged != 0, hogged != dev { AudioDevices.setHog(hogged, false); hogged = 0 }
        deviceID = dev
        if dev != 0 {
            if UserDefaults.standard.bool(forKey: K.matchSampleRate) { AudioDevices.setSampleRate(dev, newRate) }
            if UserDefaults.standard.bool(forKey: K.exclusiveMode) { AudioDevices.setHog(dev, true); hogged = dev }
            else if hogged != 0 { AudioDevices.setHog(hogged, false); hogged = 0 }
        }

        // without an output device AVAudioEngine raises an exception Swift cannot catch
        guard engine.outputNode.outputFormat(forBus: 0).channelCount > 0 else { onError?("No audio output device was found."); return }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: newRate, channels: 2) else { return }
        let p = player
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let bufs = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard bufs.count >= 2,
                  let l = bufs[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = bufs[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            mc_player_render(p, l, r, Int32(frameCount))
            return noErr
        }
        engine.attach(node)
        source = node
        engine.connect(node, to: varispeed, format: format)
        engine.connect(varispeed, to: timePitch, format: format)
        engine.connect(timePitch, to: eq, format: format)
        engine.connect(eq, to: engine.mainMixerNode, format: format)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)       // pick up the device's current format
        engine.mainMixerNode.outputVolume = 1
        mc_player_set_rate(player, newRate)
        rate = newRate
        engine.prepare()
        do { try engine.start() }
        catch { onError?("The audio output could not start: \(error.localizedDescription)") }
    }

    private func configurationChanged() {
        // the device or its format changed (unplugged, sample rate switched elsewhere): rebuild with what we had
        // AVAudioEngine stops itself when that happens; when it is still running the change was our own
        guard !restarting, rate > 0, !engine.isRunning else { return }
        configure(rate: rate, force: true)
    }

    func stop() {
        engine.stop()
        if hogged != 0 { AudioDevices.setHog(hogged, false); hogged = 0 }
    }

    /// speed 0.25...4 (1 = normal), pitch in semitones. With both neutral the two units are bypassed (bit-exact path).
    func setSpeed(_ speed: Double, semitones: Double, keepPitch: Bool) {
        let s = Float(max(0.25, min(4.0, speed)))
        let cents = Float(max(-24, min(24, semitones)) * 100)
        if keepPitch {
            varispeed.rate = 1
            varispeed.bypass = true
            timePitch.rate = s
            timePitch.pitch = cents
            timePitch.bypass = (s == 1 && cents == 0)
        } else {
            varispeed.rate = s
            varispeed.bypass = (s == 1)
            timePitch.rate = 1
            timePitch.pitch = cents
            timePitch.bypass = (cents == 0)
        }
    }

    func applyEQ() {
        let on = UserDefaults.standard.bool(forKey: K.eqEnabled)
        let gains = EQ.storedGains()
        for (i, band) in eq.bands.enumerated() where i < gains.count { band.gain = gains[i] }
        eq.globalGain = Float(UserDefaults.standard.double(forKey: K.eqPreamp))
        eq.bypass = !on
    }
}
