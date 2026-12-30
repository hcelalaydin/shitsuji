import Foundation

/// Whisper'ın kendi sözcük bölücüsü (tiktoken BPE).
///
/// whisper.cpp'nin `whisper_tokenize`'ı ASCII dışı harflerde kelimeyi keser: "konuştukları"
/// → kon·u·ş·tu·kl·ar·ı. Model böyle bölünmüş yazı görmediğinden Türkçe ipuçları işe
/// yaramaz, ses-metin puanları da anlamsızlaşır. Burada sıra sayısı belirteç numarasıdır.
public struct BPE: Sendable {
    private let rank: [[UInt8]: Int32]
    public init(vocabulary: [[UInt8]]) {
        var r: [[UInt8]: Int32] = [:]; r.reserveCapacity(vocabulary.count)
        for (i, b) in vocabulary.enumerated() where !b.isEmpty && r[b] == nil { r[b] = Int32(i) }
        rank = r
    }

    public func encode(_ s: String) -> [Int32] { Self.pieces(s).flatMap { merge(Array($0.utf8)) } }

    /// GPT-2 kuralı: baştaki tek boşlukla birlikte harf, rakam ya da işaret kümesi.
    static func pieces(_ s: String) -> [String] {
        func kind(_ c: Unicode.Scalar) -> Int {
            c.properties.isWhitespace ? 0 : (c.properties.isAlphabetic || c.properties.generalCategory == .nonspacingMark) ? 1 : c.properties.numericType != nil ? 2 : 3
        }
        var out: [String] = [], cur = String.UnicodeScalarView(), k = -1
        for c in s.precomposedStringWithCanonicalMapping.unicodeScalars {
            let q = kind(c)
            if q == 0 { if !cur.isEmpty { out.append(String(cur)) }; cur = .init(); cur.append(c); k = 0 }
            else if q == k || (k == 0 && cur.count == 1 && cur.first == " ") { cur.append(c); k = q }
            else { if !cur.isEmpty { out.append(String(cur)) }; cur = .init(); cur.append(c); k = q }
        }
        if !cur.isEmpty { out.append(String(cur)) }
        return out
    }

    private func merge(_ b: [UInt8]) -> [Int32] {
        if let r = rank[b] { return [r] }
        var p = b.map { [$0] }
        while p.count > 1 {
            var best = Int32.max, at = -1
            for i in 0..<(p.count - 1) { if let r = rank[p[i] + p[i + 1]], r < best { best = r; at = i } }
            if at < 0 { break }
            p[at] += p[at + 1]; p.remove(at: at + 1)
        }
        return p.compactMap { rank[$0] }
    }
}
