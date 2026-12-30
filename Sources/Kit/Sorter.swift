import Foundation

/// Bir kaydın hangi projeye ait olduğunu, projede geçen sözlere bakarak tahmin eder. Dil modeli gerekmez.
public enum Sorter {
    typealias Weights = [String: Double]
    public struct Bag: Sendable { var words: Weights; var language: String }

    /// Türkçe ekler yüzünden kelimenin ilk beş harfi alınır (sertifikanın, sertifikası → serti).
    public static func bag(_ t: Transcript, title: String = "") -> Bag {
        var n: [String: Int] = [:]
        for u in t.utterances { for w in Sounding.words(u.text) where w.count > 3 { n[String(w.prefix(5)), default: 0] += 1 } }
        for w in Sounding.words(title) where w.count > 2 { n[String(w.prefix(5)), default: 0] += 6 }
        return Bag(words: n.mapValues { 1 + log(Double($0)) }, language: t.language)
    }

    private static func dot(_ a: Weights, _ b: Weights) -> Double { a.count > b.count ? dot(b, a) : a.reduce(0) { $0 + $1.value * (b[$1.key] ?? 0) } }
    private static func unit(_ a: Weights) -> Weights { let l = dot(a, a).squareRoot(); return l > 0 ? a.mapValues { $0 / l } : a }

    /// `known`: kullanıcının yerleştirdikleri. Yalnızca belirgin biçimde yakın olanlar döner; kararsızsa susar.
    public static func guess(_ all: [UUID: Bag], known: [UUID: String]) -> [UUID: String] {
        scores(all, known: known).compactMapValues { s in
            guard let a = s.first, a.1 >= 0.16, a.1 >= 1.3 * (s.dropFirst().first?.1 ?? 0) else { return nil }
            return a.0
        }
    }

    static func scores(_ all: [UUID: Bag], known: [UUID: String]) -> [UUID: [(String, Double)]] {
        guard !known.isEmpty, all.count > 2 else { return [:] }
        // Kelimenin sıradanlığı kendi dilindeki konuşmalara göre ölçülür; yoksa aynı dilde konuşulan her şey birbirine benzer.
        var usual: Weights = [:]
        for g in Dictionary(grouping: all.values, by: \.language).values {
            var df: Weights = [:]
            for b in g { for k in b.words.keys { df[k, default: 0] += 1 } }
            for (k, d) in df { usual[k] = max(usual[k] ?? 0, (d + 0.5) / (Double(g.count) + 1)) }
        }
        var seen: [String: Int] = [:]
        for b in all.values { for k in b.words.keys { seen[k, default: 0] += 1 } }
        let v = all.mapValues { b in unit(b.words.reduce(into: Weights()) { let u = usual[$1.key]!; if seen[$1.key]! > 1, u < 0.4 || all.count < 8 { $0[$1.key] = $1.value * max(0.05, log(1 / u)) } }) }
        var homes: [String: Weights] = [:]
        for (id, p) in known { if let b = v[id] { homes[p, default: [:]].merge(b, uniquingKeysWith: +) } }
        homes = homes.mapValues(unit)
        return v.filter { known[$0.key] == nil && all[$0.key]!.words.count >= 25 }.mapValues { b in homes.map { ($0.key, dot(b, $0.value)) }.sorted { $0.1 > $1.1 } }
    }
}
