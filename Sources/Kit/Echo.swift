import Accelerate
import Foundation

/// Mikrofonla sistem sesi arasındaki gecikmenin kayıt boyunca izlenmesi.
///
/// Gecikme sabit değildir: saatler ayrı olduğundan yavaşça kayar, cihaz takılınca
/// sıçrar. Bu yüzden burada zamanın fonksiyonudur.
public struct DelayTrack: Codable, Sendable {
    public struct Knot: Codable, Sendable { public var at: Double; public var delay: Double }   // saniye
    public var knots: [Knot]
    /// Sistem sesi açıkken yankının ölçülebildiği pencerelerin oranı.
    public var coverage: Double
    public init(knots: [Knot], coverage: Double) { self.knots = knots; self.coverage = coverage }
    /// Kulaklıkta akustik yol yoktur; temizlenecek bir şey de yoktur.
    public var hasEcho: Bool { coverage > 0.08 && knots.count >= 2 }

    public func delay(at t: Double) -> Double {
        guard let f = knots.first, let l = knots.last else { return 0 }
        if t <= f.at { return f.delay }
        if t >= l.at { return l.delay }
        var lo = 0, hi = knots.count - 1
        while hi - lo > 1 { let m = (lo + hi) / 2; if knots[m].at <= t { lo = m } else { hi = m } }
        let a = knots[lo], b = knots[hi], u = (t - a.at) / max(b.at - a.at, 1e-9)
        // Küçük fark saat kaymasıdır (doğrusal); büyük fark sıçramadır (ortada değişir).
        if abs(b.delay - a.delay) < 0.004 { return a.delay + (b.delay - a.delay) * u }
        return u < 0.5 ? a.delay : b.delay
    }
}

public final class DelayTracker {
    private let log2n: vDSP_Length = 18
    private let n = 1 << 18
    private let setup: FFTSetup
    public init() { setup = vDSP_create_fftsetup(18, FFTRadix(kFFTRadix2))! }
    deinit { vDSP_destroy_fftsetup(setup) }

    /// Tek pencerede GCC-PHAT. mic(t) ≈ h * sys(t − d). Güven = tepe / ortalama.
    func measure(_ mic: [Float], _ sys: [Float], near: Double? = nil, reach: Double) -> (d: Double, conf: Float) {
        let sr = Double(Samples.rate)
        // İki gerçek sinyal tek karmaşık FFT'de.
        var re = mic + [Float](repeating: 0, count: n - mic.count)
        var im = sys + [Float](repeating: 0, count: n - sys.count)
        fft(&re, &im, FFTDirection(FFT_FORWARD))
        var cr = [Float](repeating: 0, count: n), ci = cr
        let lo = n * 200 / Samples.rate, hi = n * 5000 / Samples.rate
        for f in lo..<hi {
            let g = n - f
            let mr = (re[f] + re[g]) / 2, mi = (im[f] - im[g]) / 2
            let yr = (im[f] + im[g]) / 2, yi = (re[g] - re[f]) / 2
            let r = mr * yr + mi * yi, i = mi * yr - mr * yi
            let k = 1 / (sqrt(r * r + i * i) + 1e-12)
            cr[f] = r * k; ci[f] = i * k; cr[g] = cr[f]; ci[g] = -ci[f]
        }
        fft(&cr, &ci, FFTDirection(FFT_INVERSE))
        let c = Int((near ?? 0) * sr), span = Int(reach * sr)
        var best = c, bv: Float = 0, sum: Float = 0
        for l in (c - span)...(c + span) {
            let v = abs(cr[((l % n) + n) % n]); sum += v
            if v > bv { bv = v; best = l }
        }
        return (Double(best) / sr, bv / (sum / Float(2 * span + 1) + 1e-12))
    }

    private func fft(_ r: inout [Float], _ i: inout [Float], _ dir: FFTDirection) {
        r.withUnsafeMutableBufferPointer { a in i.withUnsafeMutableBufferPointer { b in
            var s = DSPSplitComplex(realp: a.baseAddress!, imagp: b.baseAddress!)
            vDSP_fft_zip(setup, &s, 1, log2n, dir)
        } }
    }

    public func track(mic: Samples, system: Samples, progress: (Double) -> Void = { _ in }) -> DelayTrack {
        let sr = Samples.rate, win = 6 * sr, hop = 5 * sr
        let total = min(mic.count, system.count)
        guard total > win else { return DelayTrack(knots: [], coverage: 0) }
        var active = 0
        var raw: [(at: Double, d: Double, conf: Float)] = []
        var s = 0
        while s + win <= total {
            autoreleasepool {
                let y = system.read(s, win), m = mic.read(s, win)
                if Sound.dB(Sound.rms(y)) > -48, Sound.dB(Sound.rms(m)) > -75 {
                    active += 1
                    let r = measure(m, y, reach: 1.2)
                    if r.conf > 11 { raw.append((Double(s + win / 2) / Double(sr), r.d, r.conf)) }
                }
            }
            s += hop
            progress(Double(s) / Double(total))
        }
        // Tek başına kalan ölçüm rastlantıdır: komşularından en az biri onu doğrulamalı.
        var good: [DelayTrack.Knot] = []
        for (i, r) in raw.enumerated() {
            let near = raw[max(0, i - 3)...min(raw.count - 1, i + 3)]
            if near.filter({ abs($0.d - r.d) < 0.004 }).count >= 3 { good.append(.init(at: r.at, delay: r.d)) }
        }
        // Sıçramanın yerini daralt.
        var out: [DelayTrack.Knot] = []
        for k in good {
            if let p = out.last, abs(k.delay - p.delay) >= 0.004 {
                var a = p.at, b = k.at
                for _ in 0..<5 where b - a > 1.5 {
                    let mid = (a + b) / 2, w = 3 * sr, st = Int(mid * Double(sr)) - w / 2
                    let m = mic.read(st, w), y = system.read(st, w)
                    let ra = correlation(m, y, p.delay)
                    let rb = correlation(m, y, k.delay)
                    if ra >= rb { a = mid } else { b = mid }
                }
                out.append(.init(at: a, delay: p.delay)); out.append(.init(at: max(b, a + 0.01), delay: k.delay))
            }
            out.append(k)
        }
        out.sort { $0.at < $1.at }
        return DelayTrack(knots: out, coverage: active == 0 ? 0 : Double(good.count) / Double(active))
    }

    /// Verilen gecikmede normalize dalga korelasyonu.
    fileprivate func correlation(_ m: [Float], _ y: [Float], _ d: Double) -> Float {
        let k = Int(d * Double(Samples.rate)); var best: Float = 0
        for o in stride(from: -32, through: 32, by: 1) {
            let l = k + o, a = max(0, l), b = min(m.count, y.count + l)
            guard b - a > 1000 else { continue }
            var dot: Float = 0
            m.withUnsafeBufferPointer { mp in y.withUnsafeBufferPointer { yp in
                vDSP_dotpr(mp.baseAddress! + a, 1, yp.baseAddress! + (a - l), 1, &dot, vDSP_Length(b - a))
            } }
            best = max(best, abs(dot))
        }
        return best
    }
}
