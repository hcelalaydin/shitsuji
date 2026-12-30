import Foundation

/// Hugging Face adreslerini ve dosya listelerini anlamak.
public enum Hub {
    public struct Variant: Hashable, Identifiable, Sendable {
        public var name: String, files: [String], bytes: Int64
        public var id: String { files[0] }
        public init(name: String, files: [String], bytes: Int64) { self.name = name; self.files = files; self.bytes = bytes }
    }

    /// "sahip/depo", depo sayfası ya da doğrudan dosya bağlantısı.
    public static func parse(_ s: String) -> (repo: String, file: String?)? {
        var s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let q = s.firstIndex(where: { $0 == "?" || $0 == "#" }) { s = String(s[..<q]) }
        for p in ["https://", "http://", "www.", "huggingface.co/", "hf.co/"] where s.hasPrefix(p) { s.removeFirst(p.count) }
        let k = s.split(separator: "/").map(String.init)
        guard k.count >= 2, k[0...1].allSatisfy({ $0.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil }), !k[0].contains(".") else { return nil }
        let repo = k[0] + "/" + k[1]
        if k.count == 2 { return (repo, nil) }
        guard ["blob", "resolve", "tree"].contains(k[2]) else { return nil }
        let rest = k.dropFirst(4).joined(separator: "/")
        return (repo, rest.isEmpty || k[2] == "tree" ? nil : rest.removingPercentEncoding ?? rest)
    }

    public static func link(_ repo: String, _ file: String) -> URL {
        URL(string: "https://huggingface.co/\(repo)/resolve/main/" + (file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file))!
    }

    /// Parçalı modeller tek seçenek olur; görüntü eki ve hızlandırıcı taslaklar tek başına çalışmadığı için elenir.
    public static func variants(_ files: [(path: String, bytes: Int64)]) -> [Variant] {
        var out: [String: Variant] = [:]
        for f in files.sorted(by: { $0.path < $1.path }) where f.path.lowercased().hasSuffix(".gguf") {
            let base = f.path.split(separator: "/").last.map(String.init) ?? f.path, low = base.lowercased()
            if low.hasPrefix("mmproj") || low.hasPrefix("mtp-") || low.hasPrefix("dflash-") || low.contains("imatrix") { continue }
            let name = base.replacingOccurrences(of: #"(-\d{5}-of-\d{5})?\.gguf$"#, with: "", options: [.regularExpression, .caseInsensitive])
            out[name, default: Variant(name: name, files: [], bytes: 0)].files.append(f.path)
            out[name]!.bytes += f.bytes
        }
        return out.values.sorted { $0.bytes < $1.bytes }
    }

    /// Modelin sığması için gereken bellek: ağırlıklar + okuduğu metin. macOS ekran kartına belleğin yaklaşık dörtte üçünü verir.
    public static func fits(_ bytes: Int64, memory: UInt64) -> Bool { Double(bytes) * 1.08 + 1.8e9 <= Double(memory) * 0.74 }
}
