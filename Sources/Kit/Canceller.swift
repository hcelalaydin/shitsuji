import Accelerate
import Foundation

/// Çevrimdışı akustik yankı iptali.
///
/// 1. Doğrusal aşama: her frekans bandında yankı, referansın son ~250 ms'inin
///    ağırlıklı toplamıdır. Ağırlıklar ~12 sn'lik bloklarda yeniden ağırlıklı en küçük
///    karelerle bulunur: kullanıcının konuştuğu kareler büyük artık verdiği için
///    kendiliğinden önemsizleşir. Bu yüzden filtre sesi kovalayamaz.
/// 2. Artık bastırma: hoparlör bozulması doğrusal değildir; kalan, öngörülen yankının
///    ölçülmüş bir oranıdır. Yalnızca bu oranla açıklanabilen enerji kısılır.
public enum Canceller {
    static let n = 1024, hop = 256, bins = 513
    static let taps = 14, ahead = 2          // ahead: hizalamanın küçük hatası için geleceğe bakan pay

    /// STFT bloğu; `re[kare * bins + bant]`.
    struct Spec { var re: [Float]; var im: [Float]; var frames: Int }

    static let window: [Float] = (0..<n).map { Float(sqrt(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(n)))) }
    static let scale: Float = 0.5            // ∑ pencere² (3/4 örtüşme) = 2

    static func analyze(_ x: [Float], _ dft: OpaquePointer) -> Spec {
        let f = max(0, (x.count - n) / hop + 1)
        var s = Spec(re: [Float](repeating: 0, count: f * bins), im: [Float](repeating: 0, count: f * bins), frames: f)
        var w = [Float](repeating: 0, count: n), z = w, a = w, b = w
        for t in 0..<f {
            x.withUnsafeBufferPointer { vDSP_vmul($0.baseAddress! + t * hop, 1, window, 1, &w, 1, vDSP_Length(n)) }
            vDSP_DFT_Execute(dft, w, z, &a, &b)
            for k in 0..<bins { s.re[t * bins + k] = a[k]; s.im[t * bins + k] = b[k] }
        }
        _ = z.withUnsafeMutableBufferPointer { $0.count }
        return s
    }

    static func synthesize(_ s: Spec, count: Int, _ dft: OpaquePointer) -> [Float] {
        var out = [Float](repeating: 0, count: count), a = [Float](repeating: 0, count: n), b = a, x = a, y = a
        for t in 0..<s.frames {
            for k in 0..<bins { a[k] = s.re[t * bins + k]; b[k] = s.im[t * bins + k] }
            for k in 1..<(n / 2) { a[n - k] = a[k]; b[n - k] = -b[k] }
            vDSP_DFT_Execute(dft, a, b, &x, &y)
            var g = scale / Float(n)
            vDSP_vsmul(x, 1, &g, &x, 1, vDSP_Length(n))
            out.withUnsafeMutableBufferPointer { o in vDSP_vma(x, 1, window, 1, o.baseAddress! + t * hop, 1, o.baseAddress! + t * hop, 1, vDSP_Length(n)) }
        }
        return out
    }

    struct Block { var error: Spec; var echo: Spec; var ratio: [Float] }

    /// Bir bloğun doğrusal aşaması. `ref`, mikrofonla aynı uzunlukta ve hizalıdır.
    static func linear(_ m: Spec, _ x: Spec) -> Block {
        let F = m.frames, L = taps
        var e = m, y = Spec(re: [Float](repeating: 0, count: F * bins), im: [Float](repeating: 0, count: F * bins), frames: F)
        var ratio = [Float](repeating: 0, count: bins)
        var xr = [Float](repeating: 0, count: F + L), xi = xr
        var mr = [Float](repeating: 0, count: F), mi = mr, er = mr, ei = mr, yr = mr, yi = mr, w = mr
        var A = [Double](repeating: 0, count: L * L * 2), bv = [Double](repeating: 0, count: L * 2)
        for k in 2..<bins {
            var ex: Float = 0
            for t in 0..<F {
                mr[t] = m.re[t * bins + k]; mi[t] = m.im[t * bins + k]
            }
            // xr[t + L] kaydırmalı: xr[t - l + ahead] erişimi sınır dışına çıkmasın.
            for t in 0..<(F + L) {
                let q = t - (L - 1) + ahead
                if q >= 0, q < F { xr[t] = x.re[q * bins + k]; xi[t] = x.im[q * bins + k]; ex += xr[t] * xr[t] + xi[t] * xi[t] } else { xr[t] = 0; xi[t] = 0 }
            }
            guard ex / Float(F) > 1e-7 else { continue }
            er = mr; ei = mi
            var hr = [Float](repeating: 0, count: L), hi = hr
            for pass in 0..<4 {
                // Ağırlık = 1 / artık gücü. İlk geçişte mikrofon gücü.
                var mean: Float = 0
                for t in 0..<F { w[t] = er[t] * er[t] + ei[t] * ei[t]; mean += w[t] }
                mean /= Float(F)
                var prev: Float = w[0]
                for t in 0..<F { let cur = w[t], nx = t + 1 < F ? w[t + 1] : cur; w[t] = 1 / (0.25 * prev + 0.5 * cur + 0.25 * nx + 0.01 * mean + 1e-9); prev = cur }
                accumulate(xr, xi, mr, mi, w, F, L, &A, &bv)
                var tr = 0.0; for i in 0..<L { tr += A[(i * L + i) * 2] }
                let load = tr / Double(L) * 1e-3 + 1e-9
                for i in 0..<L { A[(i * L + i) * 2] += load }
                guard solve(&A, &bv, L) else { break }
                for i in 0..<L { hr[i] = Float(bv[2 * i]); hi[i] = Float(bv[2 * i + 1]) }
                xr.withUnsafeBufferPointer { R in xi.withUnsafeBufferPointer { I in
                    for t in 0..<F {
                        var a: Float = 0, b: Float = 0
                        let p = R.baseAddress! + t, q = I.baseAddress! + t
                        for l in 0..<L { a += hr[l] * p[l] - hi[l] * q[l]; b += hr[l] * q[l] + hi[l] * p[l] }
                        yr[t] = a; yi[t] = b; er[t] = mr[t] - a; ei[t] = mi[t] - b
                    }
                } }
                _ = pass
            }
            var rs: [Float] = []; rs.reserveCapacity(F)
            for t in 0..<F {
                e.re[t * bins + k] = er[t]; e.im[t * bins + k] = ei[t]
                y.re[t * bins + k] = yr[t]; y.im[t * bins + k] = yi[t]
                let py = yr[t] * yr[t] + yi[t] * yi[t]
                if py > 1e-6 { rs.append((er[t] * er[t] + ei[t] * ei[t]) / py) }
            }
            if rs.count > 20 { rs.sort(); ratio[k] = rs[rs.count / 4] } else { ratio[k] = -1 }
        }
        return Block(error: e, echo: y, ratio: ratio)
    }

    private static func accumulate(_ xr: [Float], _ xi: [Float], _ mr: [Float], _ mi: [Float], _ w: [Float], _ F: Int, _ L: Int,
                                   _ A: inout [Double], _ b: inout [Double]) {
        // A[i][j] = ∑ w x_i* x_j ;  Toeplitz'e yakın yapı: aynı (j−i) farkı için kayan toplam gerekmez, doğrudan hesapla.
        xr.withUnsafeBufferPointer { R in xi.withUnsafeBufferPointer { I in w.withUnsafeBufferPointer { W in
        mr.withUnsafeBufferPointer { P in mi.withUnsafeBufferPointer { Q in
            for i in 0..<L {
                let ai = R.baseAddress! + i, bi = I.baseAddress! + i
                for j in i..<L {
                    let aj = R.baseAddress! + j, bj = I.baseAddress! + j
                    var sr = SIMD8<Float>.zero, si = sr
                    var t = 0
                    while t + 8 <= F {
                        let a = UnsafeRawPointer(ai + t).loadUnaligned(as: SIMD8<Float>.self), c = UnsafeRawPointer(bi + t).loadUnaligned(as: SIMD8<Float>.self)
                        let p = UnsafeRawPointer(aj + t).loadUnaligned(as: SIMD8<Float>.self), q = UnsafeRawPointer(bj + t).loadUnaligned(as: SIMD8<Float>.self)
                        let v = UnsafeRawPointer(W.baseAddress! + t).loadUnaligned(as: SIMD8<Float>.self)
                        sr += v * (a * p + c * q); si += v * (a * q - c * p); t += 8
                    }
                    var r = Double(sr.sum()), s = Double(si.sum())
                    while t < F { r += Double(W[t] * (ai[t] * aj[t] + bi[t] * bj[t])); s += Double(W[t] * (ai[t] * bj[t] - bi[t] * aj[t])); t += 1 }
                    A[(i * L + j) * 2] = r; A[(i * L + j) * 2 + 1] = s
                    A[(j * L + i) * 2] = r; A[(j * L + i) * 2 + 1] = -s
                }
                var r: Float = 0, s: Float = 0
                for t in 0..<F { r += W[t] * (ai[t] * P[t] + bi[t] * Q[t]); s += W[t] * (ai[t] * Q[t] - bi[t] * P[t]) }
                b[2 * i] = Double(r); b[2 * i + 1] = Double(s)
            }
        } } } } }
    }

    /// Hermitsel pozitif tanımlı sistem için karmaşık Cholesky.
    private static func solve(_ A: inout [Double], _ b: inout [Double], _ L: Int) -> Bool {
        A.withUnsafeMutableBufferPointer { A in b.withUnsafeMutableBufferPointer { b in
            for j in 0..<L {
                var d = A[(j * L + j) * 2]
                for k in 0..<j { let r = A[(j * L + k) * 2], i = A[(j * L + k) * 2 + 1]; d -= r * r + i * i }
                guard d > 0 else { return false }
                let s = d.squareRoot(); A[(j * L + j) * 2] = s
                for i in (j + 1)..<max(L, j + 1) {
                    var r = A[(i * L + j) * 2], m = A[(i * L + j) * 2 + 1]
                    for k in 0..<j {
                        let ar = A[(i * L + k) * 2], ai = A[(i * L + k) * 2 + 1], br = A[(j * L + k) * 2], bi = A[(j * L + k) * 2 + 1]
                        r -= ar * br + ai * bi; m -= ai * br - ar * bi
                    }
                    A[(i * L + j) * 2] = r / s; A[(i * L + j) * 2 + 1] = m / s
                }
            }
            for i in 0..<L {
                var r = b[2 * i], m = b[2 * i + 1]
                for k in 0..<i { let ar = A[(i * L + k) * 2], ai = A[(i * L + k) * 2 + 1]; r -= ar * b[2 * k] - ai * b[2 * k + 1]; m -= ar * b[2 * k + 1] + ai * b[2 * k] }
                let d = A[(i * L + i) * 2]; b[2 * i] = r / d; b[2 * i + 1] = m / d
            }
            for i in stride(from: L - 1, through: 0, by: -1) {
                var r = b[2 * i], m = b[2 * i + 1]
                for k in (i + 1)..<max(L, i + 1) { let ar = A[(k * L + i) * 2], ai = -A[(k * L + i) * 2 + 1]; r -= ar * b[2 * k] - ai * b[2 * k + 1]; m -= ar * b[2 * k + 1] + ai * b[2 * k] }
                let d = A[(i * L + i) * 2]; b[2 * i] = r / d; b[2 * i + 1] = m / d
            }
            return true
        } }
    }

    /// Artık yankıyı kısar. `leak`: bant başına artık/öngörü oranı.
    static func suppress(_ b: inout Block, leak: [Float]) {
        let F = b.error.frames
        var hold = [Float](repeating: 0, count: bins), past = [Float](repeating: 0, count: bins), gain = [Float](repeating: 1, count: bins)
        var near: Float = 1
        for t in 0..<F {
            var all: Float = 1e-9, kept: Float = 0
            for k in 0..<bins {
                let i = t * bins + k
                let pe = b.error.re[i] * b.error.re[i] + b.error.im[i] * b.error.im[i]
                let py = b.echo.re[i] * b.echo.re[i] + b.echo.im[i] * b.echo.im[i]
                hold[k] = max(py, hold[k] * 0.82)                    // odanın kuyruğu
                let r = 2.0 * leak[k] * hold[k] + 1e-10
                let post = max(pe / r - 1, 0)
                let prior = 0.9 * past[k] + 0.1 * post               // karar yönlendirmeli: müzikal gürültüyü önler
                let snr = max(prior, 0.5 * post)
                let g = snr / (1 + snr)
                past[k] = min(g * g * pe / r, 1e4)
                gain[k] = max(g, 0.03)
                if k > 6, k < 256 { all += pe; kept += g * g * pe }
            }
            // Karede yakın konuşmaya ait hiçbir şey kalmadıysa bütünüyle kapat; açılması hızlı, kapanması yavaş.
            let q = kept / all
            near = q > near ? q * 0.7 + near * 0.3 : near * 0.93 + q * 0.07
            let door: Float = near > 0.22 ? 1 : max(0.02, near / 0.22 * near / 0.22)
            for k in 0..<bins {
                let i = t * bins + k, a = gain[max(0, k - 1)], c = gain[k], d = gain[min(bins - 1, k + 1)]
                let g = (0.25 * a + 0.5 * c + 0.25 * d) * door
                b.error.re[i] *= g; b.error.im[i] *= g
            }
        }
    }

    /// Bloğu öncekinin taşan ucuna çapraz geçişle bağlar. İlk bloğun öncesi yoktur, olduğu gibi başlar.
    static func join(_ p: [Float], after tail: inout [Float]?, fade: Int) -> [Float] {
        var head = p
        if let tail { for q in 0..<min(fade, p.count - fade) { let u = Float(q) / Float(fade); head[q] = p[q] * u + tail[q] * (1 - u) } }
        tail = Array(p.suffix(fade))
        return Array(head.dropLast(fade))
    }

    /// Uzun kayıt: bloklar paralel, çapraz geçişle birleşir.
    /// `reference(başlangıç, adet)` hizalı sistem sesini verir.
    public static func run(mic: Samples, reference: Samples, cuts: [Double], to out: URL, linearOnly: Bool = false, progress: @escaping (Double) -> Void) throws {
        let sr = Samples.rate, total = mic.count
        // Blok sınırları: 12 sn'de bir, ama gecikme sıçramasında zorunlu.
        var edges = [0]
        let jumps = cuts.map { Int($0 * Double(sr)) }.sorted()
        while edges.last! < total {
            let a = edges.last!, natural = a + 12 * sr
            if let j = jumps.first(where: { $0 > a + 3 * sr && $0 < natural + 3 * sr }) { edges.append(min(j, total)) }
            else { edges.append(min(natural, total)) }
        }
        if edges.count > 2, total - edges[edges.count - 2] < 4 * sr { edges.remove(at: edges.count - 2) }
        let blocks = zip(edges, edges.dropFirst()).map { ($0, $1) }
        let fade = 2048, pad = n + fade
        let fwd = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD)!, inv = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .INVERSE)!
        defer { vDSP_DFT_DestroySetup(fwd); vDSP_DFT_DestroySetup(inv) }
        func specs(_ i: Int) -> (Spec, Spec, Int, Int) {
            let a = blocks[i].0 - pad, b = blocks[i].1 + pad, len = ((b - a - n) / hop + 1) * hop + n
            return (analyze(mic.read(a, len), fwd), analyze(reference.read(a, len), fwd), a, len)
        }

        // 1. geçiş: kaçak oranını kayıttan örneklenen bloklarda ölç.
        let sample = Array(stride(from: 0, to: blocks.count, by: max(1, blocks.count / 48)))
        var ratios = [[Float]](repeating: [], count: sample.count)
        ratios.withUnsafeMutableBufferPointer { R in
            nonisolated(unsafe) let R = R
            DispatchQueue.concurrentPerform(iterations: sample.count) { i in
                autoreleasepool { let (m, x, _, _) = specs(sample[i]); R[i] = linear(m, x).ratio }
            }
        }
        var leak = [Float](repeating: 0.02, count: bins)
        for k in 2..<bins {
            let v = ratios.map { $0[k] }.filter { $0 >= 0 }.sorted()
            // Kullanıcının konuştuğu bloklarda oran şişer; alttaki çeyrek yalnız-yankı bloklarıdır.
            if !v.isEmpty { leak[k] = min(max(v[v.count / 4] * 3.5, 0.002), 1) }
        }

        // 2. geçiş
        let w = try SampleWriter(out); defer { w.close() }
        var tail: [Float]?
        let wave = 16
        var i = 0
        while i < blocks.count {
            let c = min(wave, blocks.count - i)
            var pieces = [[Float]](repeating: [], count: c)
            pieces.withUnsafeMutableBufferPointer { P in
                nonisolated(unsafe) let P = P
                DispatchQueue.concurrentPerform(iterations: c) { j in
                    autoreleasepool {
                        let (m, x, _, len) = specs(i + j)
                        var b = linear(m, x)
                        if !linearOnly { suppress(&b, leak: leak) }
                        let y = synthesize(b.error, count: len, inv)
                        let (s, e) = blocks[i + j]
                        P[j] = Array(y[pad..<(pad + e - s + fade)])      // blok + sonraki bloğa taşan geçiş
                    }
                }
            }
            for p in pieces { try w.write(join(p, after: &tail, fade: fade)) }
            i += c
            progress(Double(i) / Double(blocks.count))
        }
    }
}
