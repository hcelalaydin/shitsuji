import SwiftUI
import Kit

/// Bir konuşmanın dokunmuş hâli. Bir sütun = eşit bir zaman dilimi.
///
/// Aynı kişinin kesintisiz sözü bir göbek motifidir: süresi genişliğini, ses gücü
/// yüksekliğini verir. Uzun anlatım art arda büyük göbekler, tartışma sık zikzak olur.
struct Cloth: Equatable {
    /// who −1: sessizlik. step: göbeğin yarı yüksekliği. half: kenardan inen yarım göbeğin boyu.
    struct Column: Equatable { var who: Int; var step = 0; var half = 0 }
    var columns: [Column] = []
    var dyes: [Dye] = []
    var duration: Double = 1

    static func weave(_ t: Transcript?, _ p: Profile?, duration: Double, columns n: Int, rows: Int) -> Cloth {
        guard n > 0, duration > 0 else { return Cloth() }
        let dt = duration / Double(n)
        func power(_ a: Double, _ b: Double, _ ch: Channel?) -> Double {
            guard let p else { return 0.62 }
            let i = Int(a / Profile.step), j = max(i + 1, Int((b / Profile.step).rounded(.up)))
            func peak(_ x: [UInt8]) -> Double { i < x.count ? Double(x[i..<min(j, x.count)].max() ?? 0) / 255 : 0 }
            switch ch { case .mic: return peak(p.mic); case .system: return peak(p.system); case nil: return max(peak(p.mic), peak(p.system)) }
        }
        var c = Cloth(duration: duration)
        var who = [Int](repeating: -1, count: n)
        if let t {
            c.dyes = t.speakers.map { Dye.of($0.id, in: t.speakers) }
            let index = Dictionary(uniqueKeysWithValues: t.speakers.enumerated().map { ($1.id, $0) })
            var share = [[Int: Double]](repeating: [:], count: n)
            for u in t.utterances {
                guard let k = index[u.speaker] else { continue }
                let a = max(0, Int(u.start / dt)), b = min(n - 1, Int(u.end / dt))
                guard a <= b else { continue }
                for q in a...b { share[q][k, default: 0] += min(u.end, Double(q + 1) * dt) - max(u.start, Double(q) * dt) }
            }
            for q in 0..<n { if let m = share[q].max(by: { $0.value < $1.value }), m.value > dt * 0.12 { who[q] = m.key } }
        } else {
            // Sözler henüz çıkmadı: kimin konuştuğu kanalların gücünden okunur (0 sen, 1 karşı taraf).
            c.dyes = [.madder, Dye.others[0]]
            for q in 0..<n {
                let a = Double(q) * dt, b = a + dt, m = power(a, b, .mic), s = power(a, b, .system)
                if p == nil { who[q] = 1 } else if max(m, s) > 0.25 { who[q] = Profile.mine(m, s) ? 0 : 1 }
            }
        }
        // Tek sütunluk boşluk motif bölmez.
        for q in 1..<max(1, n - 1) where who[q] == -1 && who[q - 1] == who[q + 1] { who[q] = who[q - 1] }
        c.columns = who.map { Column(who: $0) }
        var q = 0
        while q < n {
            var e = q; while e + 1 < n, who[e + 1] == who[q] { e += 1 }
            if who[q] >= 0 {
                let len = e - q + 1, mid = rows / 2, room = mid - 3          // 3 sıra: kenar suyu ve boşluk
                let ch: Channel? = t.map { $0.speakers[who[q]].id.hasPrefix("m") ? .mic : .system } ?? (who[q] == 0 ? .mic : .system)
                let loud = power(Double(q) * dt, Double(e + 1) * dt, ch)
                let reach = max(2, Int((Double(room) * min(1, 0.5 + 0.6 * loud)).rounded()))
                // Uzun söz tek geniş leke değil, art arda göbekler olur.
                let k = max(1, Int((Double(len) / Double(reach * 2 + 1)).rounded()))
                for m in 0..<k {
                    let a = q + len * m / k, b = q + len * (m + 1) / k - 1
                    guard a <= b else { continue }
                    let pw = power(Double(a) * dt, Double(b + 1) * dt, ch)
                    let top = max(2, min(reach, Int((Double(room) * min(1, 0.45 + 0.65 * pw)).rounded())))
                    for x in a...b {
                        let s = min(top, min(x - a, b - x) + 1)
                        c.columns[x] = Column(who: who[q], step: s, half: max(0, min(room - s - 1, room * 3 / 5 - s)))
                    }
                }
            }
            q = e + 1
        }
        return c
    }
}

struct Weave: View {
    var cloth: Cloth
    var knot: CGFloat = 5
    /// 0…1: bu noktaya kadar boyandı (işleniyor). Gerisi ham yün.
    var dyed: Double = 1
    var lit: [ClosedRange<Double>]? = nil
    var playhead: Double? = nil
    var fringe = true

    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: true) { g, size in
            let n = cloth.columns.count; guard n > 0 else { return }
            let inset: CGFloat = fringe ? 9 : 0
            let w = (size.width - inset * 2) / CGFloat(n), rows = max(3, Int(size.height / knot)) | 1
            let h = size.height / CGFloat(rows), mid = rows / 2
            let ground = Tone.ground
            g.fill(Path(CGRect(x: inset, y: 0, width: size.width - inset * 2, height: size.height)), with: .color(ground))
            var layers: [String: (Color, Path)] = [:]
            func put(_ c: Color, _ key: String, _ r: CGRect) { layers[key, default: (c, Path())].1.addRect(r) }
            func cell(_ x: Int, _ a: Int, _ b: Int) -> CGRect {
                CGRect(x: inset + CGFloat(x) * w, y: CGFloat(a) * h, width: w + 0.4, height: CGFloat(b - a + 1) * h + 0.2)
            }
            for x in 0..<n {
                let c = cloth.columns[x], t = (Double(x) + 0.5) / Double(n) * cloth.duration
                let on = lit == nil || lit!.contains { $0.contains(t) }
                // Kenar suyu: kilimin alt ve üst bordürü.
                let border = x % 4 < 2 ? 0 : 1
                put(Color.white.opacity(0.16), "b", cell(x, border, border)); put(Color.white.opacity(0.16), "b", cell(x, rows - 1 - border, rows - 1 - border))
                guard c.who >= 0, c.step > 0 else {
                    if x % 6 == 3 { put(Color.white.opacity(0.13), "d", cell(x, mid, mid)) }        // sessizlik: seyrek ilmek
                    continue
                }
                let isDyed = Double(x) / Double(n) < dyed
                let dye = isDyed ? cloth.dyes[min(c.who, cloth.dyes.count - 1)] : .raw
                let k = "\(isDyed ? c.who : -1)\(on ? "" : "o")", dim = on ? 1.0 : 0.14
                let s = min(c.step, mid - 3)
                // Kenarlardan inen yarım göbekler; arada kalan zemin bir zikzak çizer.
                if c.half > 0 {
                    let q = Color(dye.deep).opacity(on ? 0.62 : 0.10)
                    put(q, "0" + k, cell(x, 2, 1 + c.half)); put(q, "0" + k, cell(x, rows - 2 - c.half, rows - 3))
                }
                // Dıştan içe: koyu kenar, ana renk, zemin çizgisi, açık göbek, göz.
                put(Color(dye.deep).opacity(dim), "1" + k, cell(x, mid - s, mid + s))
                if s > 1 { put(Color(dye.main).opacity(dim), "2" + k, cell(x, mid - s + 1, mid + s - 1)) }
                if s > 4 { put(ground.opacity(on ? 1 : 0.6), "3", cell(x, mid - s + 3, mid + s - 3)) }
                if s > 5 { put(Color(dye.pale).opacity(dim), "4" + k, cell(x, mid - s + 4, mid + s - 4)) }
                if s > 7 { put(Color(dye.main).opacity(dim), "5" + k, cell(x, mid - s + 6, mid + s - 6)) }
                if s > 10 { put(ground.opacity(on ? 1 : 0.6), "6", cell(x, mid - s + 9, mid + s - 9)) }
                if s > 12 { put(Color(dye.pale).opacity(dim), "7" + k, cell(x, mid - s + 11, mid + s - 11)) }
            }
            func rank(_ k: String) -> String { (k.first!.isNumber ? "1" : "0") + k }
            for k in layers.keys.sorted(by: { rank($0) < rank($1) }) {
                g.fill(layers[k]!.1, with: .color(layers[k]!.0), style: FillStyle(antialiased: false))
            }
            // Atkı ve çözgü: ışığın kumaşta kırılması.
            var warp = Path(), weft = Path()
            for x in stride(from: 0, to: n, by: 2) { warp.addRect(CGRect(x: inset + CGFloat(x) * w, y: 0, width: w, height: size.height)) }
            for y in 0..<rows { weft.addRect(CGRect(x: inset, y: CGFloat(y + 1) * h - 0.7, width: size.width - inset * 2, height: 0.7)) }
            g.fill(warp, with: .color(.white.opacity(0.055))); g.fill(weft, with: .color(.black.opacity(0.20)))
            if fringe {
                var f = Path()
                for y in 0..<rows {
                    let cy = (CGFloat(y) + 0.5) * h, l = inset - CGFloat((y * 7) % 3)
                    f.addRect(CGRect(x: inset - l, y: cy - 0.6, width: l, height: 1.2)); f.addRect(CGRect(x: size.width - inset, y: cy - 0.6, width: l, height: 1.2))
                }
                g.fill(f, with: .color(Tone.soft.opacity(0.55)))
            }
            if let p = playhead {
                let x = inset + (size.width - inset * 2) * p / cloth.duration
                g.fill(Path(CGRect(x: x - 1.5, y: 0, width: 3, height: size.height)), with: .color(.white))
            }
        }
    }
}

/// Kaydın kilimi; veriyi kendi okur, boyuta göre dokur.
struct RecordWeave: View {
    let id: UUID
    var knot: CGFloat = 5
    var lit: [ClosedRange<Double>]? = nil
    var playhead: Double? = nil
    var onSeek: ((Double) -> Void)? = nil
    @Environment(Store.self) private var store
    @Environment(Pipeline.self) private var pipe

    var body: some View {
        GeometryReader { geo in
            let r = store.record(id), dur = max(1, r?.duration ?? 1), t = store.transcript(id)
            let n = max(8, Int(geo.size.width / knot)), rows = max(3, Int(geo.size.height / knot))
            let progress = pipe.current?.id == id ? pipe.current!.progress : (t == nil ? 0 : 1)
            Weave(cloth: Cache.shared.cloth(id, t, store.profile(id), dur, n, rows), knot: knot, dyed: progress, lit: lit, playhead: playhead)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    onSeek?(min(max(0, (v.location.x - 9) / (geo.size.width - 18)), 1) * dur)
                }, including: onSeek == nil ? .none : .all)
        }
        .accessibilityLabel(L("Konuşmanın dokuması", "Weave of the conversation"))
    }

    @MainActor final class Cache {
        static let shared = Cache()
        private var c: [String: Cloth] = [:]
        func cloth(_ id: UUID, _ t: Transcript?, _ p: Profile?, _ d: Double, _ n: Int, _ rows: Int) -> Cloth {
            // Kişi birleştirme ve yeniden işleme sonrası anahtar değişir.
            let k = "\(id)|\(n)|\(rows)|\(t?.utterances.count ?? -1)|\(t?.speakers.map(\.id).joined() ?? "")|\(p?.system.count ?? 0)|\(Int(d))"
            if let x = c[k] { return x }
            if c.count > 400 { c.removeAll() }
            let x = Cloth.weave(t, p, duration: d, columns: n, rows: rows); c[k] = x; return x
        }
    }
}
