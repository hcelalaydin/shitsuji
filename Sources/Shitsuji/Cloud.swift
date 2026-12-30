import Foundation
import Kit

/// OpenAI uyumlu herhangi bir adres (OpenAI, OpenRouter, kendi geçidin, Ollama…).
struct CloudBrain: Brain {
    let base: URL, model: String, key: String?
    var name: String { model }
    let window = 60_000

    @MainActor static func configured() -> CloudBrain? {
        let p = Prefs.shared
        guard let u = URL(string: p.cloudURL.trimmingCharacters(in: .whitespaces)), u.host != nil, !p.cloudModel.isEmpty else { return nil }
        return CloudBrain(base: u, model: p.cloudModel, key: Keys.get(.cloud))
    }

    /// Sunucudaki modellerin adları.
    @MainActor static func models() async throws -> [String] {
        guard let u = URL(string: Prefs.shared.cloudURL.trimmingCharacters(in: .whitespaces)), u.host != nil else { throw Sound.Failure(L("Adres geçerli değil.", "The address isn't valid.")) }
        struct Listing: Decodable { struct M: Decodable { var id: String }; var data: [M] }
        var r = URLRequest(url: u.appending(path: "models")); r.timeoutInterval = 15
        if let k = Keys.get(.cloud) { r.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        let (d, resp) = try await URLSession.shared.data(for: r)
        switch (resp as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: break
        case 401, 403: throw Sound.Failure(L("Anahtar kabul edilmedi.", "The key was rejected."))
        case let c: throw Sound.Failure(L("Sunucu \(c) yanıtını verdi; adres /v1 ile bitmeli.", "The server answered \(c); the address should end in /v1."))
        }
        return try JSONDecoder().decode(Listing.self, from: d).data.map(\.id).sorted()
    }

    func complete(system: String, user: String, grammar: String?, limit: Int, onText: (@Sendable (String) -> Void)?) async throws -> String {
        var r = URLRequest(url: base.appending(path: "chat/completions")); r.httpMethod = "POST"; r.timeoutInterval = 300
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key { r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        // GBNF her sağlayıcıda yok; biçimi örnekle anlat, Thinker yine de doğrular.
        let sys = grammar == nil ? system : system + "\n\nReply with ONE JSON object and nothing else, in exactly this grammar (GBNF):\n" + grammar!
        var body: [String: Any] = ["model": model, "temperature": 0.2, "messages": [["role": "system", "content": sys], ["role": "user", "content": user]]]
        if onText != nil { body["stream"] = true }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        var last: Error = Sound.Failure(L("Bulut yanıt vermedi.", "The cloud didn't answer."))
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(for: .seconds(pow(2, Double(attempt)))) }
            do {
                let (bytes, resp) = try await URLSession.shared.bytes(for: r)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else {
                    var d = Data(); for try await b in bytes { d.append(b); if d.count > 600 { break } }
                    last = Sound.Failure(L("Bulut hatası \(code): \(String(decoding: d, as: UTF8.self).prefix(200))", "Cloud error \(code): \(String(decoding: d, as: UTF8.self).prefix(200))"))
                    if code == 429 || code >= 500 || code == 401 && attempt == 0 { continue }
                    throw last
                }
                var out = ""
                if let onText {
                    for try await l in bytes.lines where l.hasPrefix("data: ") && l != "data: [DONE]" {
                        if let j = try? JSONSerialization.jsonObject(with: Data(l.dropFirst(6).utf8)) as? [String: Any],
                           let c = ((j["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any])?["content"] as? String { out += c; onText(c) }
                    }
                } else {
                    var d = Data(); for try await b in bytes { d.append(b) }
                    let j = try JSONSerialization.jsonObject(with: d) as? [String: Any]
                    out = ((j?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String ?? ""
                }
                if !out.isEmpty { return out }
                last = Sound.Failure(L("Bulut boş yanıt döndürdü.", "The cloud returned an empty answer."))
            } catch let e as URLError { last = e }
        }
        throw last
    }
}

/// AssemblyAI: iki kanal ayrı ayrı tanınır; "Ben" hiçbir zaman tahmin edilmez.
struct Assembly {
    let key: String
    private static let base = "https://api.assemblyai.com/v2/"
    private struct Reply: Decodable {
        struct W: Decodable { var text: String; var start: Int; var end: Int; var confidence: Float?; var speaker: String?; var channel: String? }
        var id: String; var status: String; var error: String?; var language_code: String?; var words: [W]?
    }
    private func request(_ path: String, _ method: String = "GET") -> URLRequest {
        var r = URLRequest(url: URL(string: Self.base + path)!); r.httpMethod = method; r.timeoutInterval = 600
        r.setValue(key, forHTTPHeaderField: "authorization"); return r
    }
    private func send<T: Decodable>(_ r: URLRequest, _: T.Type) async throws -> T {
        let (d, resp) = try await URLSession.shared.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw Sound.Failure("AssemblyAI: \(String(decoding: d, as: UTF8.self).prefix(200))") }
        return try JSONDecoder().decode(T.self, from: d)
    }

    func transcribe(_ file: URL, job: EarJob, progress: @Sendable (Double) -> Void) async throws -> Transcript {
        struct Up: Decodable { var upload_url: String }
        let (d, resp) = try await URLSession.shared.upload(for: request("upload", "POST"), fromFile: file)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw Sound.Failure(L("AssemblyAI yükleme hatası: \(String(decoding: d, as: UTF8.self).prefix(200))", "AssemblyAI upload error: \(String(decoding: d, as: UTF8.self).prefix(200))")) }
        progress(0.3)
        var body: [String: Any] = ["audio_url": try JSONDecoder().decode(Up.self, from: d).upload_url,
                                   "speech_models": ["universal-3-5-pro", "universal-2"], "multichannel": true, "speaker_labels": true]
        if job.language == "auto" { body["language_detection"] = true } else { body["language_code"] = job.language }
        if !job.glossary.isEmpty { body["keyterms_prompt"] = Array(job.glossary.prefix(200)) }
        var r = request("transcript", "POST"); r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        var t = try await send(r, Reply.self)
        let deadline = Date().addingTimeInterval(3 * 3600); var p = 0.3
        while t.status != "completed" {
            if t.status == "error" { throw Sound.Failure("AssemblyAI: \(t.error ?? L("bilinmeyen hata", "unknown error"))") }
            guard Date() < deadline else { throw Sound.Failure(L("AssemblyAI 3 saatte bitiremedi.", "AssemblyAI didn't finish within 3 hours.")) }
            try await Task.sleep(for: .seconds(4)); p += (0.97 - p) * 0.06; progress(p)
            do { t = try await send(request("transcript/" + t.id), Reply.self) } catch is URLError { }
        }
        // Kanal 1 mikrofon, 2 sistem.
        var people: [Person] = [], ids: [String: String] = [:], lines: [Utterance] = []
        for ch in [Channel.mic, .system] {
            for w in (t.words ?? []) where (w.channel == "1") == (ch == .mic) {
                let own = ch == .mic && !job.room, k = own ? "me" : (w.channel ?? "2") + (w.speaker ?? "A")
                if ids[k] == nil {
                    let id = own ? "me" : (ch == .mic ? "m" : "s") + "\(ids.count + 1)"; ids[k] = id
                    people.append(Person(id: id, name: own ? job.myName : L("Konuşmacı \(people.filter { $0.id != "me" }.count + 1)", "Speaker \(people.filter { $0.id != "me" }.count + 1)")))
                }
                let word = Word(t: " " + w.text, s: Double(w.start) / 1000, e: Double(w.end) / 1000, p: w.confidence ?? 1)
                if let l = lines.last, l.channel == ch, l.speaker == ids[k]!, word.s - l.end < 1.6, l.words.count < 90 { lines[lines.count - 1].words.append(word) }
                else { lines.append(Utterance(id: 0, speaker: ids[k]!, channel: ch, words: [word])) }
            }
        }
        guard !lines.isEmpty else { throw Sound.Failure(L("Kayıtta konuşma duyulmadı.", "No speech was heard in the recording.")) }
        lines.sort { $0.start < $1.start }
        for i in lines.indices { lines[i].id = i + 1 }
        return Transcript(language: String((t.language_code ?? "tr").prefix(2)), engine: "AssemblyAI", speakers: people, utterances: lines)
    }
}
