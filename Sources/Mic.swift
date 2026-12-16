import AVFoundation
import CoreAudio

/// Microphone → 16 kHz mono s16le chunks (40 ms). Always uses the system's default input, and restarts
/// itself when that changes (AirPods connect → AirPods; they disconnect → back to the built-in/default mic).
final class Mic {
    var onPCM: ((Data) -> Void)?
    var onLevel: ((Float) -> Void)?
    var onDevice: ((String) -> Void)?

    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private var buffer = Data()
    private var running = false
    private let q = DispatchQueue(label: "mousify.mic")
    private var listenerInstalled = false
    private var restartWork: DispatchWorkItem?
    private var peak: Float = 0
    private var frames = 0

    static func requestPermission(_ done: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: done(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { done(ok) } }
        default: done(false)
        }
    }

    func start() {
        q.async { [self] in
            running = true
            installDeviceListener()
            startEngine()
        }
    }

    func stop() {
        q.async { [self] in
            running = false
            restartWork?.cancel()
            stopEngine()
        }
    }

    private func startEngine() {
        stopEngine()
        let e = AVAudioEngine()
        let input = e.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            Log.d("mic: no input device"); return
        }
        guard let conv = AVAudioConverter(from: inFormat, to: outFormat) else { Log.d("mic: no converter"); return }
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buf, _ in self?.convert(buf, conv) }
        NotificationCenter.default.addObserver(self, selector: #selector(configChanged), name: .AVAudioEngineConfigurationChange, object: e)
        do {
            try e.start()
            engine = e
            let name = Mic.defaultInputName()
            Log.d("mic: started on «\(name)» \(Int(inFormat.sampleRate)) Hz")
            DispatchQueue.main.async { self.onDevice?(name) }
        } catch {
            Log.d("mic: start failed \(error.localizedDescription)")
        }
    }

    private func stopEngine() {
        guard let e = engine else { return }
        NotificationCenter.default.removeObserver(self, name: .AVAudioEngineConfigurationChange, object: e)
        e.inputNode.removeTap(onBus: 0)
        e.stop()
        engine = nil; buffer.removeAll()
    }

    @objc private func configChanged(_ n: Notification) { scheduleRestart("engine config changed") }

    private func scheduleRestart(_ why: String) {
        q.async { [self] in
            guard running else { return }
            restartWork?.cancel()
            let w = DispatchWorkItem { [weak self] in
                guard let self, self.running else { return }
                Log.d("mic: restarting (\(why))")
                self.startEngine()
            }
            restartWork = w
            q.asyncAfter(deadline: .now() + 0.35, execute: w)   // let Bluetooth settle
        }
    }

    private func convert(_ buf: AVAudioPCMBuffer, _ converter: AVAudioConverter) {
        let ratio = outFormat.sampleRate / buf.format.sampleRate
        let cap = AVAudioFrameCount(Double(buf.frameLength) * ratio + 32)
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buf
        }
        guard err == nil, out.frameLength > 0, let p = out.int16ChannelData?[0] else { return }
        let n = Int(out.frameLength)
        var sum: Float = 0
        for i in 0..<n { let v = Float(p[i]) / 32768; sum += v * v }
        let level = min(1, sqrt(sum / Float(n)) * 6)
        if Config.env["MOUSIFY_DEBUG"] != nil {
            peak = max(peak, level); frames += n
            if frames >= 32000 { Log.d(String(format: "mic: peak level %.3f over 2 s", peak)); peak = 0; frames = 0 }
        }
        let pcm = Data(bytes: p, count: n * 2)          // copy now: `out` is freed when this returns
        q.async { [self] in
            buffer.append(pcm)
            while buffer.count >= 1280 {            // 40 ms @ 16 kHz
                let chunk = buffer.prefix(1280)
                buffer.removeFirst(1280)
                onPCM?(Data(chunk))
            }
        }
        DispatchQueue.main.async { self.onLevel?(level) }
    }

    // MARK: default input device

    private func installDeviceListener() {
        guard !listenerInstalled else { return }
        listenerInstalled = true
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, q) { [weak self] _, _ in
            self?.scheduleRestart("default input changed → \(Mic.defaultInputName())")
        }
    }

    static func defaultInputName() -> String {
        var dev = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr else { return "?" }
        var name: Unmanaged<CFString>?; var nsize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var naddr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &naddr, 0, nil, &nsize, &name) == noErr, let n = name?.takeRetainedValue() else { return "?" }
        return n as String
    }
}

/// Test source: plays a 16 kHz mono WAV into the same pipeline in real time, then silence.
final class FileMic {
    var onPCM: ((Data) -> Void)?
    var onLevel: ((Float) -> Void)?
    private var stopped = false
    func start(_ path: String, delay: TimeInterval = 0.3) {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)), d.count > 44 else { Log.d("filemic: bad file"); return }
        var pcm = d.subdata(in: 44..<d.count)
        // find the "data" chunk properly when the header isn't 44 bytes
        if let r = d.range(of: "data".data(using: .ascii)!), r.upperBound + 4 < d.count { pcm = d.subdata(in: (r.upperBound + 4)..<d.count) }
        DispatchQueue.global().async { [self] in
            Thread.sleep(forTimeInterval: delay)
            var i = 0
            while !stopped {
                let chunk = i < pcm.count ? pcm.subdata(in: i..<min(i + 1280, pcm.count)) : Data(count: 1280)
                i += 1280
                onPCM?(chunk)
                Thread.sleep(forTimeInterval: 0.04)
                if i > pcm.count + 16000 * 2 * 20 { break }   // 20 s of trailing silence max
            }
        }
    }
    func stop() { stopped = true }
}
