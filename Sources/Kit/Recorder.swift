import AVFoundation
import Accelerate
import CoreAudio
import Foundation

/// Mikrofon ve sistem sesini TEK birleşik cihazdan, TEK saatle kaydeder.
///
/// İki ayrı API'den kaydedilen kanallar zamanla birbirinden kayar. Burada ikisi aynı geri
/// çağrıda, aynı örnek sayısıyla gelir. Cihaz değişince (kulaklık takıldı vb.) cihaz yeniden
/// kurulur ve aradaki boşluk gerçek süresi kadar sessizlikle doldurulur.
///
/// Paylaşılan ses aygıtının kazancına, örnekleme hızına, yankı ayarına dokunulmaz.
public final class Recorder: @unchecked Sendable {
    public struct Levels: Sendable { public var mic: Float = 0; public var system: Float = 0 }

    private let control = DispatchQueue(label: "shitsuji.recorder.control")
    private let io = DispatchQueue(label: "shitsuji.recorder.io", qos: .userInteractive)
    private let disk = DispatchQueue(label: "shitsuji.recorder.disk", qos: .userInitiated)
    private let lock = NSLock()

    private var tape: Tape?
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var running = false
    private var generation = 0
    private var startHost: UInt64 = 0
    private var converter: AVAudioConverter?
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var watchdog: DispatchSourceTimer?
    private var deafSince: Date?
    private var patience: TimeInterval = 15

    // lock altında
    private var levels_ = Levels()
    private var muted_ = false
    private var systemHeard_ = false
    private var others_ = false

    /// Disk dolması gibi kurtarılamayan hatalar.
    public var onFailure: (@Sendable (String) -> Void)?

    public init() {}

    public var levels: Levels { lock.withLock { let l = levels_; levels_ = Levels(); return l } }
    public var muted: Bool { get { lock.withLock { muted_ } } set { lock.withLock { muted_ = newValue } } }
    /// Bir uygulama ses çalıyor ama bize sıfır geliyorsa izin eksiktir.
    public var systemSilentWhileOthersPlay: Bool { lock.withLock { others_ && !systemHeard_ } }
    public var elapsed: Double { disk.sync { Double(tape?.frames ?? 0) / Tape.rate } }

    public func start(to url: URL) throws {
        try control.sync {
            guard !running else { return }
            let t = try Tape(url: url)
            disk.sync { tape = t }
            lock.withLock { systemHeard_ = false; others_ = false }
            startHost = mach_absolute_time()
            do { try build() } catch { t.close(); disk.sync { tape = nil }; try? FileManager.default.removeItem(at: url); throw error }
            running = true
            observe()
            watch()
        }
    }

    @discardableResult
    public func stop() -> Double {
        control.sync {
            guard running else { return 0 }
            running = false
            watchdog?.cancel(); watchdog = nil
            for (o, a, b) in listeners { var a = a; AudioObjectRemovePropertyListenerBlock(o, &a, control, b) }
            listeners = []
            teardown()
            return disk.sync {
                let s = Double(tape?.frames ?? 0) / Tape.rate
                tape?.close(); tape = nil
                return s
            }
        }
    }

    // MARK: cihaz

    private func build() throws {
        func ok(_ s: OSStatus, _ what: String) throws {
            guard s == noErr else { throw Sound.Failure(L("\(what) (hata \(s))", "\(what) (error \(s))")) }
        }
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: HAL.ownProcess().map { [$0] } ?? [])
        desc.name = "Shitsuji"; desc.isPrivate = true; desc.muteBehavior = .unmuted
        try ok(AudioHardwareCreateProcessTap(desc, &tap), L("Sistem sesi dinlenemedi", "Couldn't listen to system sound"))

        let mic = HAL.defaultDevice(input: true)
        let micOK = mic != nil && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        guard let anchor = micOK ? mic : HAL.defaultDevice(input: false), let uid = HAL.string(anchor, kAudioDevicePropertyDeviceUID) else {
            teardown(); throw Sound.Failure(L("Kullanılabilir ses aygıtı bulunamadı.", "No usable audio device was found."))
        }
        let micStreams = micOK ? HAL.streamCount(anchor, input: true) : 0
        let anchorInputs = HAL.streamCount(anchor, input: true)
        let dict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Shitsuji Recording",
            kAudioAggregateDeviceUIDKey: "com.shitsuji.rec." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: desc.uuid.uuidString, kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        let s1 = AudioHardwareCreateAggregateDevice(dict as CFDictionary, &aggregate)
        if s1 != noErr { teardown(); try ok(s1, L("Kayıt cihazı kurulamadı", "Couldn't set up the recording device")) }

        let rate = HAL.rate(aggregate) ?? HAL.rate(anchor) ?? 48_000
        let inF = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
        let outF = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Tape.rate, channels: 2, interleaved: false)!
        let conv = rate == Tape.rate ? nil : AVAudioConverter(from: inF, to: outF)
        generation += 1
        let gen = generation

        let s2 = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, io) { [weak self] _, input, time, _, _ in
            guard let self else { return }
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let first = list.first(where: { $0.mDataByteSize > 0 }) else { return }
            let n = Self.frames(first)
            guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: inF, frameCapacity: AVAudioFrameCount(n)) else { return }
            buf.frameLength = AVAudioFrameCount(n)
            let L = buf.floatChannelData![0], R = buf.floatChannelData![1]
            vDSP_vclr(L, 1, vDSP_Length(n)); vDSP_vclr(R, 1, vDSP_Length(n))
            // Mikrofon: ilk akışın ilk kanalı.
            // Aygıt değişirken akışların boyu ayrı düşebilir: her akıştan ancak kendi taşıdığı kadar okunur.
            if micStreams > 0, let b = list.first, let d = b.mData {
                cblas_scopy_(min(n, Self.frames(b)), d.assumingMemoryBound(to: Float.self), Int(b.mNumberChannels), L)
            }
            // Sistem: cihaz akışlarından sonra gelen dinleme akışı; kanalların ortalaması.
            if list.count > anchorInputs, let b = list.last, let d = b.mData {
                let c = Int(max(1, b.mNumberChannels)), p = d.assumingMemoryBound(to: Float.self), m = vDSP_Length(min(n, Self.frames(b)))
                for k in 0..<c { vDSP_vadd(R, 1, p + k, vDSP_Stride(c), R, 1, m) }
                var g = 1 / Float(c); vDSP_vsmul(R, 1, &g, R, 1, m)
            }
            if self.muted { vDSP_vclr(L, 1, vDSP_Length(n)) }
            var a: Float = 0, b: Float = 0
            vDSP_rmsqv(L, 1, &a, vDSP_Length(n)); vDSP_rmsqv(R, 1, &b, vDSP_Length(n))
            self.lock.withLock {
                self.levels_.mic = max(self.levels_.mic, a); self.levels_.system = max(self.levels_.system, b)
                if b > 0 { self.systemHeard_ = true }
            }
            let host = time.pointee.mHostTime
            self.disk.async { self.append(buf, host: host, gen: gen, conv: conv, outF: outF) }
        }
        if s2 != noErr { teardown(); try ok(s2, L("Kayıt başlatılamadı", "Couldn't start recording")) }
        let s3 = AudioDeviceStart(aggregate, proc)
        if s3 != noErr { teardown(); try ok(s3, L("Kayıt başlatılamadı", "Couldn't start recording")) }
    }

    private static func frames(_ b: AudioBuffer) -> Int { Int(b.mDataByteSize) / 4 / Int(max(1, b.mNumberChannels)) }

    private var lastGen = 0        // disk kuyruğunda
    private func append(_ buf: AVAudioPCMBuffer, host: UInt64, gen: Int, conv: AVAudioConverter?, outF: AVAudioFormat) {
        guard let tape else { return }
        do {
            // Yeni cihaz ya da kaçan ses: duvar saatine göre eksik kalan süreyi sessizlikle tamamla.
            let due = Int(HAL.seconds(host > startHost ? host - startHost : 0) * Tape.rate)
            let gap = due - tape.frames
            if (gen != lastGen && gap > 480) || gap > Int(Tape.rate / 2) { try tape.silence(gap) }
            lastGen = gen
            guard let conv else {
                try tape.write(mic: buf.floatChannelData![0], system: buf.floatChannelData![1], count: Int(buf.frameLength)); return
            }
            let cap = AVAudioFrameCount(Double(buf.frameLength) * Tape.rate / buf.format.sampleRate) + 64
            guard let o = AVAudioPCMBuffer(pcmFormat: outF, frameCapacity: cap) else { return }
            var fed = false, err: NSError?
            conv.convert(to: o, error: &err) { _, st in
                if fed { st.pointee = .noDataNow; return nil }
                fed = true; st.pointee = .haveData; return buf
            }
            if o.frameLength > 0 {
                try tape.write(mic: o.floatChannelData![0], system: o.floatChannelData![1], count: Int(o.frameLength))
            }
        } catch {
            self.tape?.close(); self.tape = nil
            onFailure?(L("Diske yazılamadı: \(error.localizedDescription). O ana kadarki kayıt güvende.", "Couldn't write to disk: \(error.localizedDescription). Everything up to that point is safe."))
        }
    }

    private func teardown() {
        if aggregate != kAudioObjectUnknown {
            if let p = proc { AudioDeviceStop(aggregate, p); AudioDeviceDestroyIOProcID(aggregate, p) }
            AudioHardwareDestroyAggregateDevice(aggregate)
        }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        proc = nil; aggregate = AudioObjectID(kAudioObjectUnknown); tap = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: değişiklikler

    private func observe() {
        for sel in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let b: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleRebuild() }
            let o = AudioObjectID(kAudioObjectSystemObject)
            if AudioObjectAddPropertyListenerBlock(o, &a, control, b) == noErr { listeners.append((o, a, b)) }
        }
    }

    private var pending = false
    /// Kulaklık takınca birkaç bildirim art arda gelir; hepsine tek kurulum yeter.
    private func scheduleRebuild(after s: Double = 0.4) {
        guard running, !pending else { return }
        pending = true
        control.asyncAfter(deadline: .now() + s) { [weak self] in
            guard let self else { return }
            pending = false
            guard running else { return }
            teardown()
            do { try build() } catch { scheduleRebuild(after: 1.5) }
        }
    }

    /// Ses akışı durduysa ya da dinleme "sağır" kaldıysa cihazı yeniden kur.
    private func watch() {
        let t = DispatchSource.makeTimerSource(queue: control)
        var last = -1
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self] in
            guard let self, running else { return }
            let f = disk.sync { self.tape?.frames ?? -1 }
            if f == last, f >= 0 { scheduleRebuild(after: 0) }
            last = f
            let playing = HAL.othersPlaying()
            let heard = lock.withLock { () -> Bool in self.others_ = playing; return self.systemHeard_ }
            if playing, !heard {
                if deafSince == nil { deafSince = Date() }
                if Date().timeIntervalSince(deafSince!) > patience { deafSince = nil; patience *= 4; scheduleRebuild(after: 0) }
            } else { deafSince = nil }
        }
        t.resume(); watchdog = t
    }
}

@inline(__always) private func cblas_scopy_(_ n: Int, _ src: UnsafePointer<Float>, _ stride: Int, _ dst: UnsafeMutablePointer<Float>) {
    var one: Float = 1
    vDSP_vsmul(src, vDSP_Stride(stride), &one, dst, 1, vDSP_Length(n))
}

/// Core Audio HAL sorguları.
public enum HAL {
    static func addr(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func defaultDevice(input: Bool) -> AudioObjectID? {
        var a = addr(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioObjectID(0), n = UInt32(4)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &id) == noErr, id != 0 else { return nil }
        return id
    }
    static func string(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var a = addr(s), v: Unmanaged<CFString>?, n = UInt32(MemoryLayout<CFString?>.size)
        guard AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v) == noErr else { return nil }
        return v?.takeRetainedValue() as String?
    }
    static func rate(_ o: AudioObjectID) -> Double? {
        var a = addr(kAudioDevicePropertyNominalSampleRate), v = 0.0, n = UInt32(8)
        return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v) == noErr && v > 0 ? v : nil
    }
    static func streamCount(_ o: AudioObjectID, input: Bool) -> Int {
        var a = addr(kAudioDevicePropertyStreams, input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput), n = UInt32(0)
        return AudioObjectGetPropertyDataSize(o, &a, 0, nil, &n) == noErr ? Int(n) / 4 : 0
    }
    static func ownProcess() -> AudioObjectID? {
        var a = addr(kAudioHardwarePropertyTranslatePIDToProcessObject), pid = getpid(), id = AudioObjectID(0), n = UInt32(4)
        let s = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 4, &pid, &n, &id)
        return s == noErr && id != 0 ? id : nil
    }
    static func othersPlaying() -> Bool {
        var a = addr(kAudioHardwarePropertyProcessObjectList), n = UInt32(0)
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &n) == noErr, n > 0 else { return false }
        var ids = [AudioObjectID](repeating: 0, count: Int(n) / 4)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &n, &ids) == noErr else { return false }
        let me = ownProcess()
        return ids.contains { id in
            guard id != me else { return false }
            var b = addr(kAudioProcessPropertyIsRunningOutput), v = UInt32(0), m = UInt32(4)
            return AudioObjectGetPropertyData(id, &b, 0, nil, &m, &v) == noErr && v == 1
        }
    }
    public static func micName() -> String? { defaultDevice(input: true).flatMap { string($0, kAudioObjectPropertyName) } }
    private static let tb: Double = { var i = mach_timebase_info_data_t(); mach_timebase_info(&i); return Double(i.numer) / Double(i.denom) / 1e9 }()
    static func seconds(_ h: UInt64) -> Double { Double(h) * tb }
}
