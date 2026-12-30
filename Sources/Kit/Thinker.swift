import Foundation

/// Bir dil modeli: yerelde (Mind süreci) ya da kullanıcının seçtiği bulut adresinde.
public protocol Brain: Sendable {
    var name: String { get }
    /// Bir istekte rahatça okunabilecek yaklaşık karakter.
    var window: Int { get }
    /// `grammar` GBNF'dir; yerel model çıktıyı bu biçimin dışına çıkaramaz.
    func complete(system: String, user: String, grammar: String?, limit: Int, onText: (@Sendable (String) -> Void)?) async throws -> String
}

/// Bağlam düzeltme, özet ve soru-cevap. Hangi modelle çalıştığını bilmez.
public struct Thinker: Sendable {
    public let brain: Brain
    public var outputLanguage: String?          // "tr", "en" ya da nil = konuşmanın dili
    /// Özette bir seferde okunan karakter. Küçük model uzun parçada madde atlar; büyük model geniş okudukça bağlamı daha iyi kurar.
    public var reach = 14_000
    public init(_ b: Brain, outputLanguage: String? = nil) { brain = b; self.outputLanguage = outputLanguage }

    // MARK: ortak

    static func line(_ u: Utterance, _ t: Transcript, marks: Bool = false) -> String {
        let body = marks && u.edited == nil
            ? u.words.map { w in w.p < 0.45 ? w.t.replacingOccurrences(of: w.t.trimmingCharacters(in: .whitespaces), with: "⟦\(w.t.trimmingCharacters(in: .whitespaces))⟧") : w.t }.joined().trimmingCharacters(in: .whitespaces)
            : u.text
        let head = "#\(u.id) \(t.name(of: u.speaker)): "
        return marks ? head + body : sentences(body).map { head + $0 }.joined(separator: "\n")
    }

    /// Uzun söz cümlelere bölünür, numarası aynı kalır: küçük model tek satırdaki ikinci konuyu kaçırıyor.
    static func sentences(_ s: String) -> [String] {
        guard s.count > 160 else { return [s] }
        var out: [String] = [], cur = ""
        for w in s.split(separator: " ") {
            cur += (cur.isEmpty ? "" : " ") + w
            if cur.count > 60, let c = w.last, ".?!…".contains(c) { out.append(cur); cur = "" }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Söz sınırlarından bölünmüş parçalar.
    static func split(_ t: Transcript, size: Int, marks: Bool = false) -> [String] {
        var out: [String] = [], cur = ""
        for u in t.utterances {
            let l = line(u, t, marks: marks) + "\n"
            if !cur.isEmpty, cur.count + l.count > size { out.append(cur); cur = "" }
            cur += l
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Özet için cümle cümle numaralı satırlar ve her satırın ait olduğu söz.
    static func numbered(_ t: Transcript, size: Int) -> (parts: [String], source: [Int: Int]) {
        var out: [String] = [], cur = "", source: [Int: Int] = [:], n = 0
        for u in t.utterances {
            for s in sentences(u.text) {
                n += 1; source[n] = u.id
                let l = "#\(n) \(t.name(of: u.speaker)): \(s)\n"
                if !cur.isEmpty, cur.count + l.count > size { out.append(cur); cur = "" }
                cur += l
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return (out, source)
    }

    static func decode<T: Decodable>(_: T.Type, _ s: String) -> T? {
        guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b else { return nil }
        return try? JSONDecoder().decode(T.self, from: Data(s[a...b].utf8))
    }

    /// Bozuk yanıtta bir kez daha dener; yine olmazsa o parçayı nil sayar.
    private func ask<T: Decodable>(_ type: T.Type, _ system: String, _ user: String, _ grammar: String, limit: Int) async throws -> T? {
        for _ in 0..<2 {
            let s = try await brain.complete(system: system, user: user, grammar: grammar, limit: limit, onText: nil)
            if let v = Self.decode(T.self, s) { return v }
        }
        return nil
    }

    private func languageName(_ t: Transcript) -> String {
        switch outputLanguage ?? t.language { case "tr": "Turkish"; case "en": "English"; case let x: Locale(identifier: "en").localizedString(forLanguageCode: x) ?? "the language of the conversation" }
    }

    // MARK: bağlamdan şüphe

    struct Reading: Decodable { var terms: [String]; var lines: [String] }
    /// Tanıma motorunun emin olamadığı bir yer ve çevresi.
    struct Spot { var utterance: Int; var range: Range<Int>; var text: String; var sure: Double }

    /// Her parçadan en şüpheli yerler.
    static func spots(_ us: ArraySlice<Utterance>, most: Int) -> [Spot] {
        var out: [Spot] = []
        for u in us where u.edited == nil && u.words.count > 2 {
            var i = 0
            while i < u.words.count {
                guard u.words[i].p < 0.6, u.words[i].t.filter(\.isLetter).count > 2 else { i += 1; continue }
                var j = i, low = u.words[i].p
                while j + 1 < u.words.count, j - i < 10, u.words[(j + 1)...min(j + 3, u.words.count - 1)].contains(where: { $0.p < 0.6 }) { j += 1; low = min(low, u.words[j].p) }
                let r = max(0, i - 6)..<min(u.words.count, j + 7)
                out.append(Spot(utterance: u.id, range: r, text: u.words[r].map(\.t).joined().trimmingCharacters(in: .whitespaces), sure: Double(low)))
                i = j + 1
            }
        }
        return out.sorted { $0.sure < $1.sure }.prefix(most).sorted { ($0.utterance, $0.range.lowerBound) < ($1.utterance, $1.range.lowerBound) }
    }

    /// Yanlış duyulmuş olabilecek yerler. Bunlar yalnızca öneri; kararı ses verir (Ear, verify).
    public func doubts(_ t: Transcript, glossary: [String], progress: @Sendable (Double) -> Void) async throws -> [Doubt] {
        let system = """
        You repair automatic speech recognition output of work meetings\(t.language == "tr" ? ", mostly Turkish mixed with English technical terms" : ""). The recognizer \
        writes sounds without understanding them: foreign terms become \(t.language == "tr" ? "Turkish" : "familiar") syllables, product and person names are mangled, one word is split in two, \
        a common word replaces a rare one.
        You get a transcript part for context, then numbered fragments the recognizer was unsure about.
        "terms": names, products and technical terms of this conversation that are NOT in the known list, in their correct real-world spelling; may be empty.
        "lines": every fragment in order, written as it was REALLY SAID. Replace words that make no sense with the similar sounding word that does. \
        Copy everything that already makes sense letter by letter, including broken grammar and repetitions. Never shorten, translate or rephrase.
        """
        let known = glossary.isEmpty ? "" : "Known names and terms: \(glossary.prefix(120).joined(separator: ", "))\n\n"
        var parts: [ArraySlice<Utterance>] = [], from = 0, size = 0
        for (i, u) in t.utterances.enumerated() {
            size += u.text.count + 20
            if size > 6_000 { parts.append(t.utterances[from...i]); from = i + 1; size = 0 }
        }
        if from < t.utterances.count { parts.append(t.utterances[from...]) }
        let byID = Dictionary(uniqueKeysWithValues: t.utterances.map { ($0.id, $0) })
        var out: [Doubt] = [], terms = glossary
        for (i, p) in parts.enumerated() {
            let spots = Self.spots(p, most: 14)
            if !spots.isEmpty {
                let body = p.map { Self.line($0, t) }.joined(separator: "\n")
                let list = spots.enumerated().map { "\($0 + 1). \($1.text)" }.joined(separator: "\n")
                let grammar = #"""
                root ::= "{\"terms\":[" (term ("," term){0,11})? "],\"lines\":[" line \#(String(repeating: "\",\" line ", count: spots.count - 1)) "]}"
                term ::= "\"" [^"\\\x00-\x1f]{1,40} "\""
                line ::= "\"" [^"\\\x00-\x1f]{1,260} "\""
                """#
                if let r = try await ask(Reading.self, system, known + "Transcript part:\n\(body)\n\nFragments:\n\(list)", grammar, limit: 1_500) {
                    terms += r.terms
                    for (s, l) in zip(spots, r.lines) {
                        guard let u = byID[s.utterance] else { continue }
                        for (h, n) in Self.changes(u.words[s.range].map { $0.t.trimmingCharacters(in: .whitespaces) }, l.replacing(#/^\s*\d+[.)]\s+/#, with: "").split(separator: " ").map(String.init)) {
                            out.append(Doubt(utterance: s.utterance, heard: h, proposed: n))
                        }
                    }
                }
            }
            progress(Double(i + 1) / Double(parts.count))
        }
        out += Self.echoes(of: terms, in: t)
        // Sözlükteki yazım geçerlidir (KERAFİ → Kerafi).
        for i in out.indices { if let g = glossary.first(where: { Sounding.words($0) == Sounding.words(out[i].proposed) || $0.lowercased() == out[i].proposed.lowercased() }) { out[i].proposed = g } }
        var seen = Set<String>()
        return out.filter { Sounding.near($0.heard, $0.proposed) && seen.insert("\($0.utterance)|\($0.heard)|\($0.proposed)".lowercased()).inserted }
    }

    /// İki yazım arasındaki kelime farkları: (duyulan, önerilen).
    static func changes(_ a: [String], _ b: [String]) -> [(String, String)] {
        let x = a.map { Sounding.words($0).joined() }, y = b.map { Sounding.words($0).joined() }
        var m = [[Int]](repeating: [Int](repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in stride(from: x.count - 1, through: 0, by: -1) { for j in stride(from: y.count - 1, through: 0, by: -1) { m[i][j] = x[i] == y[j] ? m[i + 1][j + 1] + 1 : max(m[i + 1][j], m[i][j + 1]) } }
        var i = 0, j = 0, out: [(String, String)] = []
        while i < x.count || j < y.count {
            if i < x.count, j < y.count, x[i] == y[j] { i += 1; j += 1; continue }
            let p = i, q = j
            while i < x.count || j < y.count, !(i < x.count && j < y.count && x[i] == y[j]) {
                if j >= y.count || (i < x.count && m[i + 1][j] >= m[i][j + 1]) { i += 1 } else { j += 1 }
            }
            if i > p, j > q, i - p <= 4, j - q <= 4 { out.append((a[p..<i].joined(separator: " "), b[q..<j].joined(separator: " "))) }
        }
        return out
    }

    /// Bilinen bir terime sesçe çok yakın ama başka yazılmış yerler ("Kera Fi", "KERAPİ" → Kerafi).
    public static func echoes(of terms: [String], in t: Transcript) -> [Doubt] {
        var out: [Doubt] = [], done = Set<String>()
        let known = Set(terms.map { Sounding.words($0).joined() })
        for term in terms where done.insert(term.lowercased()).inserted {
            let k = Sounding.key(term).count, n = Sounding.words(term).count
            guard k >= 5, n <= 3 else { continue }
            for u in t.utterances where u.edited == nil {
                for len in max(1, n - 1)...(n + 1) where len <= u.words.count {
                    for i in 0...(u.words.count - len) {
                        let raw = u.words[i..<(i + len)].map(\.t).joined().trimmingCharacters(in: CharacterSet(charactersIn: " .,?!…"))
                        // Ek kesmeden sonradır, terimle karşılaştırılmaz ama korunur.
                        let cut = raw.lastIndex { "'’".contains($0) }, stem = cut.map { String(raw[..<$0]) } ?? raw, tail = cut.map { String(raw[$0...]) } ?? ""
                        guard !known.contains(Sounding.words(stem).joined()), abs(Sounding.key(stem).count - k) <= 1, Sounding.distance(stem, term) <= 0.25 else { continue }
                        out.append(Doubt(utterance: u.id, heard: raw, proposed: term + tail))
                    }
                }
            }
        }
        return out
    }

    // MARK: özet

    struct Item: Codable { var text: String; var ev: [Int]; var owner: String?; var due: String? }
    struct Topic: Codable { var title: String; var gist: String; var from: Int }
    struct Notes { var topics: [Topic] = []; var decisions: [Item] = []; var actions: [Item] = []; var questions: [Item] = [] }
    /// Model parçayı bir kez baştan sona okur ve her maddeyi türüyle yazar; ayrı listelere dağıtırken madde kaybediyordu.
    struct Entry: Decodable { var kind: String; var text: String; var owner: String?; var due: String?; var ev: [Int] }
    struct Open: Decodable { var text: String; var ev: [Int] }
    struct Reply: Decodable { var items: [Entry]; var topics: [Topic]; var open: [Open] }
    struct Head: Decodable { var title: String; var gist: String }

    /// Uzun kayıtta bölüm başına daha az konu: bütün toplantı 16 bölümü geçmesin.
    static func noteGrammar(topics: Int, open: Int, items: Int) -> String { #"""
    root ::= "{\"facts\":[" (fact ("," fact){0,\#(items - 1)})? "],\"items\":[" (item ("," item){0,\#(items - 1)})? "],\"topics\":[" topic ("," topic){0,\#(topics - 1)} "],\"open\":[" (open ("," open){0,\#(open - 1)})? "]}"
    open ::= "{\"text\":" str ",\"ev\":[" ints "]}"
    item ::= "{\"kind\":\"" ("decision" | "action") "\",\"text\":" str ",\"owner\":" (short | "null") ",\"due\":" (short | "null") ",\"ev\":[" ints "]}"
    topic ::= "{\"title\":" short ",\"gist\":" str ",\"from\":" int "}"
    ints ::= int ("," int){0,3}
    int ::= [0-9]{1,5}
    fact ::= "\"" [^"\\\x00-\x1f]{1,110} "\""
    short ::= "\"" [^"\\\x00-\x1f]{1,70} "\""
    str ::= "\"" [^"\\\x00-\x1f]{1,320} "\""
    """# }

    public func summarize(_ t: Transcript, notes user: String?, progress: @Sendable (Double) -> Void) async throws -> Summary {
        let lang = languageName(t)
        let rules = """
        You take meeting notes from a transcript. Each line is "#id speaker: words". The transcript is machine made and can contain misheard words.
        Write in \(lang); keep technical terms as spoken. Be concrete: names, numbers, systems. No filler such as "the team discussed". Never spell out an acronym unless a speaker did.
        "facts": first go from the first line to the last and collect, in a few words each, every approval, refusal, amount, date, deadline and promise.
        "items": then turn every fact that is one of these into an entry, in order; skip the rest:
        - decision: something that was approved, agreed or settled. An open proposal is not a decision.
        - action: what is left to do AFTER the meeting because somebody said they or somebody else will do it. Steps people try live during the call (open this screen, click that, try again) are not actions. "text" is a short instruction without the owner's name (Turkish: "Teklifi gönder", not "Ali teklifi göndermek"). "owner" is the speaker name exactly as written in the transcript or a name that was said, otherwise null. "due" only if somebody said when, in their words, otherwise null. Never write a calendar date nobody said.
        - "ev": ids of the lines that prove the item. "owner" and "due" are null for decisions. Never invent.
        - topics: what was talked about, in order. "gist" says what was actually said or concluded, one or two sentences. "from" is the id of the line where the topic starts.
        - open: only a problem that still blocks the work when the meeting ends and that nobody answered or took on. Questions people ask each other while talking do not belong here; usually this list is empty.
        A single line can hold several items. Examples: "bütçe 10 bin olarak onaylandı" is a decision; "raporu Ayşe pazartesi yollar" is an action.
        """
        let (parts, source) = Self.numbered(t, size: min(brain.window, reach))
        guard !parts.isEmpty else { throw Sound.Failure(L("Özetlenecek konuşma yok.", "There is no speech to summarise.")) }
        let context = (user?.isEmpty == false) ? "The user's own notes about this meeting: \(user!)\n\n" : ""
        var all = Notes(), got = 0
        for (i, p) in parts.enumerated() {
            if let n = try await ask(Reply.self, rules, context + "Transcript part \(i + 1) of \(parts.count):\n" + p, Self.noteGrammar(topics: max(3, min(5, 16 / parts.count)), open: max(1, min(3, 6 / parts.count)), items: parts.count > 2 ? 6 : 10), limit: 2_200) {
                got += 1
                all.topics += n.topics.compactMap { x in source[x.from].map { Topic(title: x.title, gist: x.gist, from: $0) } }
                func lines(_ x: [Int]) -> [Int] { var o: [Int] = []; for l in x { if let u = source[l], !o.contains(u) { o.append(u) } }; return o }
                all.questions += n.open.map { Item(text: $0.text, ev: lines($0.ev)) }
                for e in n.items {
                    let act = e.kind == "action"
                    let x = Item(text: e.text.trimmingCharacters(in: CharacterSet(charactersIn: " .")), ev: lines(e.ev), owner: act ? e.owner : nil, due: act ? e.due : nil)
                    if act { all.actions.append(x) } else { all.decisions.append(x) }
                }
            }
            progress(0.85 * Double(i + 1) / Double(parts.count))
        }
        guard got > 0 else { throw Sound.Failure(L("Model anlaşılır bir özet üretemedi.", "The model couldn't produce a usable summary.")) }

        // Uzun kayıtta parça parça toplanan adaylar bir de yan yana okunur. Model yeniden yazmaz, yalnızca numara seçer.
        if parts.count > 1 { try await pick(&all) }
        progress(0.93)

        let outline = all.topics.map { "- \($0.title): \($0.gist)" }.joined(separator: "\n")
            + "\nDecisions:\n" + all.decisions.map { "- " + $0.text }.joined(separator: "\n")
            + "\nActions:\n" + all.actions.map { "- \($0.text) (\($0.owner ?? "?"))" }.joined(separator: "\n")
        let head = try await ask(Head.self, """
        Write the headline of these meeting notes in \(lang).
        "title": what this meeting was about, at most 7 words, specific enough to find it months later. No date, no word like "meeting" or "toplantı". Never spell out an acronym.
        "gist": two or three plain sentences a person who missed it needs: what it was, what came out of it, what is still open.
        """, context + outline, #"""
        root ::= "{\"title\":\"" [^"\\\x00-\x1f]{3,80} "\",\"gist\":\"" [^"\\\x00-\x1f]{10,700} "\"}"
        """#, limit: 400)
        progress(1)

        func points(_ x: [Item]) -> [Point] {
            x.compactMap { i in
                i.ev.isEmpty ? nil : Point(text: i.text, evidence: i.ev, owner: said(i.owner, i.ev), due: said(i.due, i.ev))      // dayanağı olmayan madde yazılmaz
            }
        }
        // Kişi ve tarih yalnızca konuşmacı adıysa ya da o sözlerin yakınında gerçekten söylendiyse yazılır.
        let at = Dictionary(uniqueKeysWithValues: t.utterances.enumerated().map { ($1.id, $0) })
        func said(_ s: String?, _ ev: [Int]) -> String? {
            guard let s, !s.isEmpty, s.lowercased() != "null" else { return nil }
            if t.speakers.contains(where: { $0.name == s }) { return s }
            let near = Set(ev.compactMap { at[$0] }.flatMap { i in t.utterances[max(0, i - 3)...min(t.utterances.count - 1, i + 3)].flatMap { Sounding.words($0.text) } }.map { $0.prefix(4) })
            let w = Sounding.words(s).filter { $0.count > 1 }
            return !w.isEmpty && w.allSatisfy { near.contains($0.prefix(4)) } ? s : nil
        }
        // Sahipsiz, tarihsiz "yapılacak"lar yığılmışsa bunlar canlı bir çalışmanın adımlarıdır, söz verilmiş iş değil.
        var todo = points(all.actions)
        if todo.filter({ $0.owner == nil && $0.due == nil }).count > 5 { todo.removeAll { $0.owner == nil && $0.due == nil } }
        return Summary(
            title: (head?.title).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-\"“”")) } ?? all.topics.first?.title ?? L("Adsız", "Untitled"), gist: head?.gist ?? "",
            chapters: all.topics.sorted { $0.from < $1.from }.map { Chapter(title: $0.title, gist: $0.gist, from: $0.from) },
            decisions: points(all.decisions), actions: todo, questions: points(all.questions), engine: brain.name)
    }

    private struct Pick: Decodable { var actions: [Int]; var decisions: [Int]; var open: [Int] }
    private func pick(_ n: inout Notes) async throws {
        func list(_ x: [Item]) -> String { x.isEmpty ? "(none)" : x.enumerated().map { "\($0 + 1). \($1.text)\($1.owner.map { " (\($0))" } ?? "")\($1.due.map { ", \($0)" } ?? "")" }.joined(separator: "\n") }
        guard n.actions.count + n.decisions.count + n.questions.count > 3 else { return }
        guard let p = try await ask(Pick.self, """
        Below are candidate notes of ONE long meeting, collected part by part. Most are noise. Return only the numbers worth keeping, most important first.
        "actions": work somebody promised to do or was asked to do AFTER the meeting: prepare, send, ask someone, test later, learn, report. Never keep a step that people \
        carried out or tried on screen during the meeting: choosing a value, filling a field, clicking, typing, looking something up, explaining, finding a byte or character. It is normal to keep only one or two, or none.
        "decisions": what was settled and still matters next week.
        "open": problems still unsolved at the end.
        Keep only one of the entries that say the same thing.
        """, "Topics:\n\(n.topics.map { "- \($0.title): \($0.gist)" }.joined(separator: "\n"))\n\nActions:\n\(list(n.actions))\n\nDecisions:\n\(list(n.decisions))\n\nOpen:\n\(list(n.questions))", #"""
        root ::= "{\"actions\":[" (int ("," int){0,23})? "],\"decisions\":[" (int ("," int){0,9})? "],\"open\":[" (int ("," int){0,3})? "]}"
        int ::= [0-9]{1,3}
        """#, limit: 200) else { return }
        // Seçim önem sırasında gelir, liste toplantının sırasında kalır.
        func keep(_ x: [Item], _ k: [Int]) -> [Item] { let s = Set(k); return x.enumerated().filter { s.contains($0.offset + 1) }.map(\.element) }
        n.actions = keep(n.actions, p.actions); n.decisions = keep(n.decisions, p.decisions); n.questions = keep(n.questions, p.open)
    }

    // MARK: soru

    /// Yanıt akarken dayandığı sözleri [#12] biçiminde gösterir.
    public func answer(_ q: String, _ t: Transcript, onText: @escaping @Sendable (String) -> Void) async throws -> String {
        let system = """
        You answer questions about one meeting using only its transcript. Each line is "#id speaker: words". Answer in the language of the question, briefly and directly.
        After each claim cite the lines that support it like [#12]. If the transcript does not contain the answer, say so in one sentence.
        """
        let parts = Self.split(t, size: brain.window)
        var body = parts.first ?? ""
        if parts.count > 1 { body = Self.relevant(q, t, budget: brain.window) }
        return try await brain.complete(system: system, user: "Transcript:\n\(body)\nQuestion: \(q)", grammar: nil, limit: 700, onText: onText)
    }

    /// Uzun kayıtta soruyla kelime paylaşan sözler, komşularıyla birlikte.
    static func relevant(_ q: String, _ t: Transcript, budget: Int) -> String {
        let keys = Sounding.words(q).filter { $0.count > 2 }.map { String($0.prefix(5)) }
        var df: [String: Int] = [:]
        let toks = t.utterances.map { u in Set(Sounding.words(u.text).map { String($0.prefix(5)) }) }
        for k in keys { df[k] = toks.filter { $0.contains(k) }.count }
        let score = toks.map { s in keys.reduce(0.0) { $0 + (s.contains($1) ? log(Double(toks.count) / Double(max(1, df[$1]!))) + 0.1 : 0) } }
        var keep = Set<Int>(), used = 0
        for i in score.indices.sorted(by: { score[$0] > score[$1] }) {
            for j in max(0, i - 2)...min(score.count - 1, i + 3) where !keep.contains(j) {
                let n = t.utterances[j].text.count + 20
                guard used + n < budget else { continue }
                keep.insert(j); used += n
            }
            if used > budget * 9 / 10 { break }
        }
        return keep.sorted().map { line(t.utterances[$0], t) }.joined(separator: "\n") + "\n"
    }
}

/// Kabaca "kulağa benzer mi?" ölçüsü; Türkçe ve İngilizce yazımı aynı kaba seslere indirger.
public enum Sounding {
    public static func words(_ s: String) -> [String] {
        s.lowercased(with: Locale(identifier: "tr")).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    static func key(_ s: String) -> [Character] {
        var x = words(s).joined()
        for (a, b) in [("ph", "f"), ("sh", "ş"), ("ch", "ç"), ("ck", "k"), ("qu", "kv"), ("x", "ks"), ("w", "v"), ("q", "k"), ("c", "k"), ("ğ", ""),
                       ("ı", "i"), ("ü", "u"), ("ö", "o"), ("ş", "s"), ("ç", "s"), ("j", "s"), ("z", "s"), ("d", "t"), ("b", "p"), ("g", "k"), ("y", "i"), ("e", "a"), ("h", "")] {
            x = x.replacingOccurrences(of: a, with: b)
        }
        var out: [Character] = []
        for c in x where out.last != c { out.append(c) }
        return out
    }
    public static func distance(_ a: String, _ b: String) -> Double {
        let x = key(a), y = key(b)
        guard !x.isEmpty, !y.isEmpty else { return 1 }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var prev = row[0]; row[0] = i
            for j in 1...y.count {
                let c = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (x[i - 1] == y[j - 1] ? 0 : 1)); prev = c
            }
        }
        return Double(row[y.count]) / Double(max(x.count, y.count))
    }
    public static func near(_ a: String, _ b: String) -> Bool { distance(a, b) <= 0.55 }
}
