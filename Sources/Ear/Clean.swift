import AVFoundation
import Accelerate
import FluidAudio
import Foundation
import Kit

/// Yankı temizleme: gecikmeyi izle → sistem sesini mikrofonun saatine hizala →
/// hizalı referansla yapay sinir ağı (LocalVQE) yankıyı çıkarsın.
///
/// Orijinal kayda hiç dokunulmaz ve ses aygıtına hiçbir ayar yapılmaz.
enum Clean {
    struct Result { var mic: Samples; var system: Samples; var track: DelayTrack }

    static func run(_ job: EarJob) async throws -> Result {
        let work = URL(fileURLWithPath: job.work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let micRaw = work.appending(path: "mic.f32"), sysRaw = work.appending(path: "sys.f32")
        let micOut = work.appending(path: "mic.clean.f32"), sysOut = work.appending(path: "sys.aligned.f32")

        Signal(stage: "clean", progress: 0).emit()
        try await withThrowingTaskGroup(of: Void.self) { g in
            if let s = job.stereo {
                let u = URL(fileURLWithPath: s)
                g.addTask { try Sound.decode(u, channel: 0, to: micRaw) }
                g.addTask { try Sound.decode(u, channel: 1, to: sysRaw) }
            } else {
                // Dışarıdan alınan tek dosya "system" sayılır; mikrofon sessizdir.
                if let m = job.mic { g.addTask { try Sound.decode(URL(fileURLWithPath: m), channel: nil, to: micRaw) } }
                if let y = job.system { g.addTask { try Sound.decode(URL(fileURLWithPath: y), channel: nil, to: sysRaw) } }
            }
            try await g.waitForAll()
        }
        for u in [micRaw, sysRaw] where !FileManager.default.fileExists(atPath: u.path) { try SampleWriter(u).close() }
        let mic = try Samples(url: micRaw), sys = try Samples(url: sysRaw)
        guard mic.count > 0, sys.count > 0 else {
            return Result(mic: mic, system: sys, track: DelayTrack(knots: [], coverage: 0))
        }
        let track = DelayTracker().track(mic: mic, system: sys) { Signal(stage: "clean", progress: 0.35 * $0).emit() }

        // Sistem kanalını mikrofon saatine hizala.
        let sr = Samples.rate, block = 10 * sr, total = max(mic.count, sys.count)
        let sw = try SampleWriter(sysOut)
        var p = 0
        while p < total {
            let n = min(block, total - p)
            try sw.write(align(sys, track, p, n)); p += n
        }
        sw.close()
        let aligned = try Samples(url: sysOut)
        guard track.hasEcho else {
            Signal(stage: "clean", progress: 1).emit()
            return Result(mic: mic, system: aligned, track: track)
        }

        let k = track.knots
        let jumps = zip(k, k.dropFirst()).filter { abs($1.delay - $0.delay) >= 0.004 }.map { ($0.at + $1.at) / 2 }
        try Canceller.run(mic: mic, reference: aligned, cuts: jumps, to: micOut,
                          linearOnly: ProcessInfo.processInfo.environment["LINEAR"] != nil) {
            Signal(stage: "clean", progress: 0.35 + 0.65 * $0).emit()
        }
        try gate(raw: mic, clean: micOut)
        return Result(mic: try Samples(url: micOut), system: aligned, track: track)
    }

    /// Gerçek konuşmada temizlik enerjiyi birkaç dB düşürür; yalnız yankıda 10 dB'den çok.
    /// Beklenen ayrım: söz 1–5 dB, yankı kırıntısı 8–28 dB.
    /// Yankıdan ibaret anlar burada tamamen susturulur; tanıma motoru hayalet cümle duymaz.
    static func gate(raw: Samples, clean url: URL) throws {
        let src = try Samples(url: url), f = 1600, total = src.count / f + 1
        var a = [Float](repeating: 0, count: total), b = a
        for i in 0..<total {
            let x = Sound.rms(raw.read(i * f, f)), y = Sound.rms(src.read(i * f, f)); a[i] = x * x; b[i] = y * y
        }
        var open = [Float](repeating: 1, count: total)
        for i in 0..<total {
            let r = max(0, i - 4)...min(total - 1, i + 4)
            let before: Float = a[r].reduce(1e-9, +), after: Float = b[r].reduce(1e-9, +)
            let d: Float = 10 * log10(before / after)
            open[i] = 1 - 0.98 * min(1, max(0, (d - 7) / 2))
        }
        let tmp = url.appendingPathExtension("g")
        let w = try SampleWriter(tmp)
        var prev = open[0]
        for i in 0..<total {
            var x = src.read(i * f, min(f, src.count - i * f)); guard !x.isEmpty else { break }
            var g = prev, step = (open[i] - prev) / Float(x.count)
            x.withUnsafeMutableBufferPointer { vDSP_vrampmul($0.baseAddress!, 1, &g, &step, $0.baseAddress!, 1, vDSP_Length($0.count)) }
            prev = open[i]; try w.write(x)
        }
        w.close()
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    /// [p, p+n) aralığı için sys(t − d(t)). Gecikme 0,5 sn'lik dilimlerde güncellenir.
    static func align(_ sys: Samples, _ track: DelayTrack, _ p: Int, _ n: Int) -> [Float] {
        guard !track.knots.isEmpty else { return sys.read(p, n) }
        let sr = Samples.rate, step = sr / 2
        var out: [Float] = []; out.reserveCapacity(n)
        var q = p
        while q < p + n {
            let k = min(step, p + n - q)
            let d = Int((track.delay(at: Double(q) / Double(sr)) * Double(sr)).rounded())
            out += sys.read(q - d, k); q += k
        }
        return out
    }

    /// Dinleme kopyası: temiz mikrofon + 48 kHz orijinal sistem sesi, hizalı ve tek kanal.
    static func render(_ job: EarJob, _ r: Result, to out: URL) throws {
        let p = Profile(mic: Profile.measure(r.mic), system: Profile.measure(r.system))
        try? JSONEncoder().encode(p).write(to: out.deletingLastPathComponent().appending(path: "profile.json"))
        let rate = 48_000.0
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        let tmp = out.deletingPathExtension().appendingPathExtension("part.m4a")
        try? FileManager.default.removeItem(at: tmp)
        var file: AVAudioFile? = try AVAudioFile(forWriting: tmp, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let src = (job.system ?? job.stereo).flatMap { try? AVAudioFile(forReading: URL(fileURLWithPath: $0)) }
        let native = src.map { $0.processingFormat.sampleRate == rate } ?? false
        let srcCh = job.stereo != nil ? 1 : 0
        let total = Double(max(r.mic.count, r.system.count)) / Double(Samples.rate)
        var t = 0.0; let len = 10.0
        while t < total {
            try autoreleasepool {
                let n = Int((min(len, total - t) * rate).rounded())
                guard n > 0 else { return }
                let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
                buf.frameLength = AVAudioFrameCount(n)
                let o = buf.floatChannelData![0]
                vDSP_vclr(o, 1, vDSP_Length(n))
                add(upsample(r.mic.read(Int(t * 16_000) - 8, n / 3 + 24)), into: o, n)
                if native, let src {
                    let d = r.track.delay(at: t)
                    let from = Int(((t - d) * rate).rounded()), a = max(0, from), b = min(Int(src.length), from + n)
                    if b > a {
                        let s = AVAudioPCMBuffer(pcmFormat: src.processingFormat, frameCapacity: AVAudioFrameCount(b - a))!
                        src.framePosition = AVAudioFramePosition(a)
                        try src.read(into: s, frameCount: AVAudioFrameCount(b - a))
                        let ch = s.floatChannelData![min(srcCh, Int(src.processingFormat.channelCount) - 1)]
                        vDSP_vadd(o + (a - from), 1, ch, 1, o + (a - from), 1, vDSP_Length(s.frameLength))
                    }
                } else {
                    add(upsample(r.system.read(Int(t * 16_000) - 8, n / 3 + 24)), into: o, n)
                }
                var lo: Float = -1, hi: Float = 1
                vDSP_vclip(o, 1, &lo, &hi, o, 1, vDSP_Length(n))
                try file!.write(from: buf)
            }
            t += len
        }
        file = nil
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.moveItem(at: tmp, to: out)
    }

    /// Bulut tanıma için iki kanallı temiz kopya: sol mikrofon, sağ sistem.
    static func pair(_ r: Result, to out: URL) throws {
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 2, interleaved: false)!
        try? FileManager.default.removeItem(at: out)
        let file = try AVAudioFile(forWriting: out, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 64_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let total = max(r.mic.count, r.system.count), n = 1 << 16
        for p in stride(from: 0, to: total, by: n) {
            let c = min(n, total - p), b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(c))!
            b.frameLength = AVAudioFrameCount(c)
            b.floatChannelData![0].update(from: r.mic.read(p, c), count: c)
            b.floatChannelData![1].update(from: r.system.read(p, c), count: c)
            try file.write(from: b)
        }
    }

    /// 16 → 48 kHz: araya sıfır koyup 48 dokunuşluk pencereli sinc ile süz. Girdinin ilk 8 örneği ön pay.
    private static let kernel: [Float] = (0..<49).map { i in
        let x = Double(i - 24) / 3
        let sinc = x == 0 ? 1 : sin(.pi * x) / (.pi * x)
        return Float(sinc * (0.5 + 0.5 * cos(.pi * Double(i - 24) / 25)))
    }
    private static func upsample(_ x: [Float]) -> [Float] {
        var z = [Float](repeating: 0, count: x.count * 3)
        for i in x.indices { z[i * 3] = x[i] }
        var out = [Float](repeating: 0, count: z.count - 48)
        vDSP_conv(z, 1, kernel, 1, &out, 1, vDSP_Length(out.count), 49)
        return out                      // out[0] ↔ z[24] ↔ x[8]
    }
    private static func add(_ x: [Float], into o: UnsafeMutablePointer<Float>, _ n: Int) {
        vDSP_vadd(o, 1, x, 1, o, 1, vDSP_Length(min(n, x.count)))
    }
}
