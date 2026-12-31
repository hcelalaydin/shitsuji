import FluidAudio
import Foundation
import Kit

enum Transcribe {
    struct Output: Codable { var transcript: Transcript; var track: DelayTrack }

    static func run(_ job: EarJob) async throws -> Output {
        let sound = try await Clean.run(job)
        try? Clean.render(job, sound, to: URL(fileURLWithPath: job.work).appending(path: "play.m4a"))

        // Dinle
        Signal(stage: "listen", progress: 0).emit()
        let ear = try Listener(models: job.models, whisper: job.whisper)
        var parts: [(Channel, Samples, [Listener.Chunk])] = []
        for (ch, s) in [(Channel.mic, sound.mic), (.system, sound.system)] where s.count > 8_000 {
            let c = Listener.chunks(ear.speech(s))
            if !c.isEmpty { parts.append((ch, s, c)) }
        }
        guard !parts.isEmpty else { throw Sound.Failure(L("Kayıtta konuşma duyulmadı.", "No speech was heard in the recording.")) }

        // Dil bütün kayıttan oylanır; kısa bir "okay" yüzünden dil değişmez.
        var main = job.language
        var votes: [String: Double] = [:]
        if main == "auto" {
            for (_, s, c) in parts { votes.merge(ear.language(s, c)) { $0 + $1 } }
            main = votes.max { $0.value < $1.value }?.key ?? "tr"
        }
        let other = Lang.other(than: main, votes: votes)

        let total = parts.reduce(0) { $0 + $1.2.reduce(0) { $0 + $1.count } }
        var done = 0
        var heard: [Channel: [Word]] = [:]
        for (ch, s, chunks) in parts {
            var tail = ""
            for c in chunks {
                try autoreleasepoolThrowing {
                    let prompt = Self.prompt(job.glossary, tail)
                    var h = ear.hear(s, c, language: main, prompt: prompt)
                    // Güven düşükse öbür dili dene; hangisi sese daha iyi uyuyorsa o kalır.
                    if job.language == "auto", h.score < -0.55, c.count > 24_000 {
                        let alt = ear.hear(s, c, language: other, prompt: Self.prompt(job.glossary, ""))
                        if alt.score > h.score + 0.12 { h = alt }
                    }
                    if Self.believable(h, seconds: Double(c.count) / 16_000) {
                        heard[ch, default: []] += h.words
                        let sure = h.words.filter { $0.p > 0.4 }.count * 2 > h.words.count
                        tail = sure && h.language == main ? String(h.words.suffix(24).map(\.t).joined()) : ""
                    } else { tail = "" }
                }
                done += c.count
                Signal(stage: "listen", progress: Double(done) / Double(total)).emit()
            }
        }

        // Kim konuştu?
        Signal(stage: "who", progress: 0).emit()
        var speakers: [Person] = [], lines: [Utterance] = [], unsplit = false
        if let w = heard[.system], !w.isEmpty {
            let r = try await Who.separate(sound.system, w, job: job, prefix: "s", first: 1)
            speakers += r.speakers; lines += r.lines; unsplit = r.unsplit
        }
        Signal(stage: "who", progress: 0.7).emit()
        if let w = heard[.mic], !w.isEmpty {
            var mine: [Utterance]
            if job.room {
                let r = try await Who.separate(sound.mic, w, job: job, prefix: "m", first: speakers.count + 1)
                speakers += r.speakers; mine = r.lines; unsplit = unsplit || r.unsplit
            } else {
                mine = Who.lines(w.map { ($0, "me") }, .mic)
            }
            mine = Who.withoutLeak(mine, heard[.system] ?? [])
            if heard[.system] != nil, let raw = try? Samples(url: URL(fileURLWithPath: job.work).appending(path: "mic.f32")) {
                mine.removeAll { Who.isEcho($0, raw: raw, clean: sound.mic) }
            }
            if !job.room, !mine.isEmpty { speakers.insert(Person(id: "me", name: job.myName), at: 0) }
            lines += mine
        }
        lines.sort { ($0.start, $0.end) < ($1.start, $1.end) }
        for i in lines.indices { lines[i].id = i + 1 }
        let used = Set(lines.map(\.speaker))
        speakers.removeAll { !used.contains($0.id) }
        guard !lines.isEmpty else { throw Sound.Failure(L("Kayıtta anlaşılır konuşma yok.", "No understandable speech in the recording.")) }
        let engine = job.whisper.replacingOccurrences(of: "ggml-", with: "whisper ").replacingOccurrences(of: ".bin", with: "")
        var t = Transcript(language: main, engine: engine, speakers: speakers, utterances: lines)
        if unsplit { t.unsplit = true }
        return Output(transcript: t, track: sound.track)
    }

    static func autoreleasepoolThrowing(_ f: () throws -> Void) throws { try autoreleasepool { try f() } }

    static func prompt(_ glossary: [String], _ tail: String) -> String {
        // Whisper en sondaki ipucuna en çok güvenir: önce terimler, sonra konuşmanın akışı.
        let g = glossary.isEmpty ? "" : glossary.prefix(60).joined(separator: ", ") + "."
        return [g, tail.trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static let ghosts = ["altyazı m.k", "altyazı", "izlediğiniz için teşekkür", "abone ol", "thanks for watching", "thank you for watching",
                                 "subscribe", "amara.org", "subtitles by", "bir sonraki videoda"]
    /// Whisper'ın sessizlikte uydurduğu kalıpları ve tekrar döngülerini ayıklar.
    static func believable(_ h: Listener.Heard, seconds: Double) -> Bool {
        guard !h.words.isEmpty else { return false }
        let text = h.words.map(\.t).joined().lowercased(with: Locale(identifier: "tr"))
        if h.words.count < 14, ghosts.contains(where: text.contains) { return false }
        if h.words.count <= 3, ["müzik", "music", "alkış", "applause"].contains(where: text.contains) { return false }
        if h.score < -1.1 { return false }
        let w = h.words.map { $0.t.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if w.count >= 5, Double(Set(w.map { $0.filter(\.isLetter) }).count) / Double(w.count) <= 0.34 { return false }     // "Tom, Tom, Tom…"
        if w.count >= 24, Double(Set(w).count) / Double(w.count) < 0.22 { return false }
        return Double(w.count) / max(seconds, 0.5) < 9
    }
}

enum Who {
    /// Konuşmacı modelini (~35 MB) önceden indirir; ilk kayıt internetsiz de işlensin.
    static func prepare() async throws { try await OfflineDiarizerManager(config: OfflineDiarizerConfig()).prepareModels() }

    /// Sesler ayrılamazsa transkript çöpe gitmez: herkes tek konuşmacı olur ve kayıt bunu söyler.
    static func separate(_ s: Samples, _ words: [Word], job: EarJob, prefix: String, first: Int) async throws -> (speakers: [Person], lines: [Utterance], unsplit: Bool) {
        let ch: Channel = prefix == "m" ? .mic : .system
        func single(_ unsplit: Bool) -> (speakers: [Person], lines: [Utterance], unsplit: Bool) {
            let id = prefix + "1"
            return ([Person(id: id, name: L("Konuşmacı \(first)", "Speaker \(first)"))], lines(words.map { ($0, id) }, ch), unsplit)
        }
        var cfg = OfflineDiarizerConfig()
        cfg.postProcessing.exclusiveSegments = true
        if let n = job.speakers { cfg.clustering.numSpeakers = n }
        let m = OfflineDiarizerManager(config: cfg)
        let r: DiarizationResult
        do { try await m.prepareModels(); r = try await m.process(audio: s.read(0, s.count)) }
        catch OfflineDiarizationError.noSpeechDetected { return single(false) }
        catch { NSLog("Shitsuji: konuşmacılar ayrılamadı: \(error.localizedDescription)"); return single(true) }
        let segs = r.segments.map { (a: Double($0.startTimeSeconds), b: Double($0.endTimeSeconds), id: $0.speakerId) }.sorted { $0.a < $1.a }
        guard !segs.isEmpty else { return single(false) }
        // Her kelimeye en yakın konuşmacı dilimi.
        var j = 0
        var tagged: [(Word, String)] = words.map { w in
            let t = (w.s + w.e) / 2
            while j + 1 < segs.count, segs[j].b < t, abs(segs[j + 1].a - t) < abs(segs[j].b - t) || segs[j + 1].a <= t { j += 1 }
            var best = segs[j], bd = Double.infinity
            for k in max(0, j - 2)...min(segs.count - 1, j + 2) {
                let d = t < segs[k].a ? segs[k].a - t : max(0, t - segs[k].b)
                if d < bd { bd = d; best = segs[k] }
            }
            return (w, best.id)
        }
        smooth(&tagged)

        // İlk konuşan 1 olur; adlar konuşma sırasını izler.
        var order: [String] = []
        for (_, id) in tagged where !order.contains(id) { order.append(id) }
        var people: [Person] = [], map: [String: String] = [:], taken = Set<String>()
        for (i, id) in order.enumerated() {
            let sid = prefix + "\(i + 1)"; map[id] = sid
            let v = r.speakerDatabase?[id]
            let hit = v.flatMap { v in job.voices.compactMap { k in k.voice.map { (k, cosine(v, $0)) } }
                .filter { !taken.contains($0.0.name) }.max { $0.1 < $1.1 } }
            if let hit, hit.1 > 0.6 {
                taken.insert(hit.0.name)
                people.append(Person(id: sid, name: hit.0.name, voice: v, guessed: true))
            } else {
                people.append(Person(id: sid, name: L("Konuşmacı \(first + i)", "Speaker \(first + i)"), voice: v))
            }
        }
        return (people, lines(tagged.map { ($0.0, map[$0.1]!) }, ch), false)
    }

    /// Cümle ortasında bir-iki kelimelik konuşmacı sıçraması ölçüm hatasıdır.
    static func smooth(_ t: inout [(Word, String)]) {
        var i = 0
        while i < t.count {
            var k = i; while k + 1 < t.count, t[k + 1].1 == t[i].1 { k += 1 }
            if i > 0, k + 1 < t.count, t[i - 1].1 == t[k + 1].1, k - i < 2, t[k].0.e - t[i].0.s < 0.6,
               t[i].0.s - t[i - 1].0.e < 0.4, t[k + 1].0.s - t[k].0.e < 0.4 {
                for q in i...k { t[q].1 = t[i - 1].1 }
            }
            i = k + 1
        }
        // Konuşmacı değişimi en yakın cümle sonuna oturur (±2 kelime).
        i = 1
        while i < t.count {
            if t[i].1 != t[i - 1].1, !ends(t[i - 1].0) {
                if i >= 2, ends(t[i - 2].0) { t[i - 1].1 = t[i].1 }
                else if i + 1 < t.count, ends(t[i].0), t[i + 1].1 == t[i].1 { t[i].1 = t[i - 1].1; i += 1 }
            }
            i += 1
        }
    }
    static func ends(_ w: Word) -> Bool { w.t.last.map { ".?!…".contains($0) } ?? false }

    static func lines(_ t: [(Word, String)], _ ch: Channel) -> [Utterance] {
        var out: [Utterance] = []
        for (w, s) in t {
            if let l = out.last, l.speaker == s, w.s - l.end < 1.6, !(ends(l.words.last!) && (l.words.count > 45 || w.s - l.end > 0.9)), l.words.count < 90 {
                out[out.count - 1].words.append(w)
            } else { out.append(Utterance(id: 0, speaker: s, channel: ch, words: [w])) }
        }
        return out
    }

    /// Son güvenlik ağı: temizlikten kaçan yankı, karşı tarafın aynı andaki sözünü tekrarlar.
    static func withoutLeak(_ mine: [Utterance], _ system: [Word]) -> [Utterance] {
        guard !system.isEmpty else { return mine }
        let sys = system.sorted { $0.s < $1.s }
        return mine.filter { u in
            let own = Sounding.words(u.text)
            guard own.count >= 2 else {
                // Tek kelime ancak karşı taraf tam o anda aynı kelimeyi söylüyorsa düşer.
                return !sys.contains { abs($0.s - u.start) < 0.5 && Sounding.words($0.t) == own }
            }
            let near = Set(sys.lazy.filter { $0.s > u.start - 1.5 && $0.s < u.end + 1.5 }.flatMap { Sounding.words($0.t) })
            return Double(own.filter(near.contains).count) / Double(own.count) < 0.65
        }
    }

    /// Temizlik, söylendiği anlarda enerjinin çoğunu aldıysa o söz odadan değil hoparlörden gelmiştir.
    /// Beklenen: gerçek söz en çok 4 dB, yankıdan doğan cümleler 8–13 dB düşüyor.
    static func isEcho(_ u: Utterance, raw: Samples, clean: Samples) -> Bool {
        var a = 1e-9, b = 1e-9
        for w in u.words {
            let p = Int(w.s * 16_000), n = max(1600, Int((w.e - w.s) * 16_000))
            let x = Double(Sound.rms(raw.read(p, n))), y = Double(Sound.rms(clean.read(p, n)))
            a += x * x * Double(n); b += y * y * Double(n)
        }
        return 10 * log10(a / b) > 6.5
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count else { return 0 }
        var d = 0.0, x = 0.0, y = 0.0
        for i in a.indices { d += Double(a[i] * b[i]); x += Double(a[i] * a[i]); y += Double(b[i] * b[i]) }
        return d / (sqrt(x * y) + 1e-9)
    }
}

/// Dil modelinin önerilerini ses kaydına sorar.
enum Verify {
    static func run(_ job: EarJob, _ t: Transcript) throws -> [Doubt] {
        let work = URL(fileURLWithPath: job.work)
        func open(_ a: String, _ b: String) throws -> Samples {
            let u = work.appending(path: a)
            return try Samples(url: FileManager.default.fileExists(atPath: u.path) ? u : work.appending(path: b))
        }
        let mic = try open("mic.clean.f32", "mic.f32"), sys = try open("sys.aligned.f32", "sys.f32")
        let ear = try Listener(models: job.models, whisper: job.whisper, precise: false)
        let by = Dictionary(uniqueKeysWithValues: t.utterances.map { ($0.id, $0) })
        return job.doubts.enumerated().map { i, d in
            var d = d
            if let u = by[d.utterance], let r = span(u, d.heard) {
                // Kelimenin çevresinden en çok ±12 kelimelik pencere.
                let a = max(0, r.lowerBound - 12), b = min(u.words.count - 1, r.upperBound + 12)
                let before = u.words[a..<r.lowerBound].map(\.t).joined(), after = u.words[(r.upperBound + 1)..<(b + 1)].map(\.t).joined()
                let mid = u.words[r].map(\.t).joined()
                let tail = mid.trimmingCharacters(in: .whitespaces).last.map { ".,?!".contains($0) ? String($0) : "" } ?? ""
                let x = before + mid + after, y = before + " " + d.proposed.trimmingCharacters(in: CharacterSet(charactersIn: ".,?! ")) + tail + after
                let p = ear.scores(u.channel == .mic ? mic : sys, from: u.words[a].s - 0.25, to: u.words[b].e + 0.35,
                                   language: t.language, prompt: Transcribe.prompt(job.glossary.filter { $0 != d.proposed } + [d.proposed], ""), candidates: [x, y])
                if p[0].isFinite, p[1].isFinite { d.support = p[1] - p[0] }
            }
            Signal(stage: "verify", progress: Double(i + 1) / Double(job.doubts.count)).emit()
            return d
        }
    }

    /// Sözün içinde "heard" kelimelerinin yeri.
    static func span(_ u: Utterance, _ heard: String) -> ClosedRange<Int>? {
        let h = Sounding.words(heard); guard !h.isEmpty else { return nil }
        let w = u.words.map { Sounding.words($0.t).joined() }
        guard w.count >= h.count else { return nil }
        for i in 0...(w.count - h.count) where Array(w[i..<(i + h.count)]) == h { return i...(i + h.count - 1) }
        return nil
    }
}
