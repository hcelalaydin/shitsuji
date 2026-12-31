import AppKit
import Foundation
import Kit
import Observation

/// Yardımcı süreci çalıştırır, stdout satırlarını iletir. Süreç çökerse yalnızca o iş düşer.
final class Helper: @unchecked Sendable {
    struct Crash: LocalizedError { var errorDescription: String? { L("Motor beklenmedik biçimde durdu.", "The engine stopped unexpectedly.") } }
    private let p = Process()
    @MainActor private static var live: [ObjectIdentifier: Process] = [:]
    /// Uygulama kapanırken arkada süreç bırakma.
    @MainActor static func stopAll() { for p in live.values where p.isRunning { p.terminate() }; MindHost.shared.stop() }

    static func url(_ name: String) -> URL {
        Bundle.main.executableURL!.deletingLastPathComponent().appending(path: name)
    }

    func run(_ name: String, _ args: [String], onSignal: @escaping @Sendable (Signal) -> Void) async throws {
        p.executableURL = Self.url(name); p.environment = Lang.environment; p.arguments = args; p.qualityOfService = .userInitiated
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        let state = Box(), key = ObjectIdentifier(p), proc = p
        await MainActor.run { Self.live[key] = proc }
        defer { Task { @MainActor in Self.live[key] = nil } }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
                p.terminationHandler = { _ in }
                do { try p.run() } catch { k.resume(throwing: error); return }
                Thread.detachNewThread { [p] in
                    var buf = Data()
                    while true {
                        let d = out.fileHandleForReading.availableData
                        if d.isEmpty { break }
                        buf.append(d)
                        while let nl = buf.firstIndex(of: 10) {
                            if let s = try? JSONDecoder().decode(Signal.self, from: buf[buf.startIndex..<nl]) {
                                if let e = s.error { state.error = e }
                                onSignal(s)
                            }
                            buf.removeSubrange(buf.startIndex...nl)
                        }
                    }
                    p.waitUntilExit()
                    if p.terminationStatus == 0, p.terminationReason == .exit { k.resume() }
                    else if state.cancelled { k.resume(throwing: CancellationError()) }
                    else if let e = state.error { k.resume(throwing: Sound.Failure(e)) }
                    else { k.resume(throwing: Crash()) }
                }
            }
        } onCancel: { state.cancelled = true; if p.isRunning { p.terminate() } }
    }
    private final class Box: @unchecked Sendable { var error: String?; var cancelled = false }
}

/// Kayıttan özete giden yol. Her adım diske yazılır; sonraki adım başarısız olursa öncekiler durur.
@MainActor @Observable
final class Pipeline {
    static let shared = Pipeline()
    struct Work: Equatable { var id: UUID; var label: String; var progress: Double }
    private(set) var current: Work?
    private(set) var queue: [UUID] = []
    /// Kayıt sürerken ağır iş başlatılmaz: bilgisayar toplantıya kalsın.
    var paused = false { didSet { if !paused { next() } else if prefs.linger >= 0, MindHost.shared.state == .idle { MindHost.shared.stop() } } }
    private var depth: [UUID: Depth] = [:]
    private var task: Task<Void, Never>?
    private let store = Store.shared, prefs = Prefs.shared

    func enqueue(_ id: UUID, _ how: Depth = .all) {
        guard current?.id != id, !queue.contains(id) else { return }
        depth[id] = how
        store.update(id) { $0.problem = nil }
        queue.append(id); next()
    }
    func cancel(_ id: UUID) {
        queue.removeAll { $0 == id }
        if current?.id == id { task?.cancel() }
    }
    /// Transkripti olup özeti olmayanlar (özet kapalıyken alınanlar gibi).
    var unsummarized: [Record] { store.records.filter { $0.stage == .transcribed && !busy($0.id) } }
    var unwatched: Bool { current == nil && queue.isEmpty }
    func busy(_ id: UUID) -> Bool { current?.id == id || queue.contains(id) }

    private func next() {
        guard task == nil, !paused, !queue.isEmpty else { return }
        let id = queue.removeFirst()
        current = Work(id: id, label: L("Hazırlanıyor", "Preparing"), progress: 0)
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Transkript")
        task = Task {
            do { try await process(id) }
            catch is CancellationError { }
            catch {
                store.update(id) { r in r.problem = error.localizedDescription; if r.stage == .recorded { r.stage = .failed } }
            }
            ProcessInfo.processInfo.endActivity(awake)
            try? FileManager.default.removeItem(at: store.file(id, "work"))
            depth[id] = nil; current = nil; task = nil; Projects.shared.refresh(); next()
        }
    }

    private func show(_ label: String, _ p: Double) {
        guard let id = current?.id else { return }
        current = Work(id: id, label: label, progress: p)
    }
    nonisolated private func report(_ label: String, _ a: Double, _ b: Double) -> @Sendable (Double) -> Void {
        { p in Task { @MainActor in self.show(label, a + (b - a) * p) } }
    }

    // MARK: adımlar

    private func process(_ id: UUID) async throws {
        guard let r = store.record(id) else { return }
        let how = depth[id] ?? .all
        if store.has(id, "tape.caf") {
            show(L("Ses saklanıyor", "Saving audio"), 0.01)
            let a = store.file(id, "tape.caf"), b = store.file(id, "audio.m4a")
            try await Task.detached { try Tape.compress(a, to: b) }.value
        }
        try Task.checkCancellation()
        if how == .keep { return }
        if r.stage == .recorded || r.stage == .failed || store.transcript(id) == nil {
            try await transcribe(id, r)
            store.update(id) { $0.stage = .transcribed }
        }
        try Task.checkCancellation()
        if how == .listen || prefs.mind == .off { return }
        try await summarize(id)
        store.update(id) { $0.stage = .done; $0.problem = nil }
    }

    private func job(_ id: UUID, _ r: Record) throws -> EarJob {
        let work = store.file(id, "work")
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var j = EarJob(work: work.path, models: store.models.path)
        if store.has(id, "audio.m4a") { j.stereo = store.file(id, "audio.m4a").path }
        else {
            if store.has(id, "mic.m4a") { j.mic = store.file(id, "mic.m4a").path }
            if store.has(id, "system.m4a") { j.system = store.file(id, "system.m4a").path }
        }
        guard j.stereo != nil || j.mic != nil || j.system != nil else { throw Sound.Failure(L("Bu kaydın ses dosyası yok.", "This recording has no audio file.")) }
        if let e = ModelRoom.shared.current(.ears) { j.whisper = e.local ?? e.pieces[0].file }
        j.language = prefs.language; j.glossary = prefs.glossary; j.room = r.room; j.speakers = r.people
        j.voices = prefs.recognize ? store.voices : []; j.myName = prefs.myName
        return j
    }

    private func ear(_ j: EarJob, _ map: [String: (String, Double, Double)]) async throws {
        let f = URL(fileURLWithPath: j.work).appending(path: "job.json")
        try JSONEncoder().encode(j).write(to: f)
        let on: @Sendable (Signal) -> Void = { s in
            if let st = s.stage, let p = s.progress, let m = map[st] { self.report(m.0, m.1, m.2)(p) }
            if s.stage == "listen", s.progress == 0 { Task { @MainActor in self.sketch(URL(fileURLWithPath: j.work)) } }
        }
        do { try await Helper().run("Ear", [f.path], onSignal: on) }
        catch is Helper.Crash { try await Helper().run("Ear", [f.path], onSignal: on) }      // bir kez daha dene
    }

    private struct EarOutput: Decodable { var transcript: Transcript }

    private func transcribe(_ id: UUID, _ r: Record) async throws {
        var j = try job(id, r)
        let work = URL(fileURLWithPath: j.work)
        var t: Transcript
        if prefs.ears == .cloud {
            guard let key = Keys.get(.assembly) else { throw Sound.Failure(L("AssemblyAI anahtarı girilmemiş (Ayarlar → Motorlar).", "No AssemblyAI key yet (Settings → Engines).")) }
            j.mode = .clean
            try await ear(j, ["clean": (L("Yankı temizleniyor", "Removing echo"), 0.02, 0.2)])
            try keep(id, work)
            t = try await Assembly(key: key).transcribe(work.appending(path: "pair.m4a"), job: j, progress: report(L("AssemblyAI dinliyor", "AssemblyAI is transcribing"), 0.2, 0.75))
        } else {
            guard ModelRoom.shared.current(.ears) != nil else {
                throw Sound.Failure(L("Dinleme modeli yok. Ayarlar → Modeller'den indir ya da AssemblyAI'ı seç.", "No speech model. Download one in Settings → Models or choose AssemblyAI."))
            }
            if !FileManager.default.fileExists(atPath: store.models.appending(path: Engine.voice.file).path) { try await ModelRoom.shared.companions() }
            try await ear(j, ["clean": (L("Yankı temizleniyor", "Removing echo"), 0.02, 0.1), "listen": (L("Dinleniyor", "Transcribing"), 0.1, 0.62), "who": (L("Sesler ayrılıyor", "Separating speakers"), 0.62, 0.66)])
            try keep(id, work)
            t = try JSONDecoder().decode(EarOutput.self, from: Data(contentsOf: work.appending(path: "result.json"))).transcript
        }
        store.set(t, id)                         // düzeltme adımı başarısız olsa da transkript elde kalsın
        guard prefs.ears == .mac, prefs.mend else { return }
        // İkinci dinleyiş: dil modeli şüphelenir, ses karar verir.
        do {
            let doubts: [Doubt]
            if prefs.mind == .cloud, let b = CloudBrain.configured() {
                doubts = try await Thinker(b).doubts(t, glossary: prefs.glossary, progress: report(L("Bağlam denetleniyor", "Checking context"), 0.66, 0.76))
            } else if prefs.mind == .mac, let e = ModelRoom.shared.current(.mind) {
                var m = MindJob(mode: .refine, transcript: t, model: ModelRoom.shared.path(e)); m.glossary = prefs.glossary
                doubts = try JSONDecoder().decode([Doubt].self, from: try await mind(m, work, L("Bağlam denetleniyor", "Checking context"), 0.66, 0.76))
            } else { doubts = Thinker.echoes(of: prefs.glossary, in: t) }        // dil modeli yoksa sözlük tek başına da işe yarar
            if !doubts.isEmpty {
                // Dar bellekte iki model yan yana durmaz.
                if ModelRoom.memory < 25_000_000_000, prefs.mind == .mac { MindHost.shared.stop() }
                j.mode = .verify; j.doubts = doubts
                try await ear(j, ["verify": (L("Şüpheli yerler yeniden dinleniyor", "Listening again to doubtful parts"), 0.76, 0.8)])
                let v = try JSONDecoder().decode([Doubt].self, from: Data(contentsOf: work.appending(path: "verified.json")))
                t = Mender.apply(v, to: t)
                store.set(t, id)
            }
        } catch is CancellationError { throw CancellationError() } catch { NSLog("Shitsuji: bağlam düzeltme atlandı: \(error.localizedDescription)") }
    }

    /// Ses gücü izi hazır olur olmaz kilime işlenir; boyanan desen beklerken görünür.
    private func sketch(_ work: URL) {
        guard let id = current?.id, let d = try? Data(contentsOf: work.appending(path: "profile.json")), let p = try? JSONDecoder().decode(Profile.self, from: d) else { return }
        store.set(p, id)
    }

    private func keep(_ id: UUID, _ work: URL) throws {
        for f in ["play.m4a", "profile.json"] where FileManager.default.fileExists(atPath: work.appending(path: f).path) {
            let to = store.file(id, f); try? FileManager.default.removeItem(at: to)
            try FileManager.default.moveItem(at: work.appending(path: f), to: to)
        }
        store.forget(id)
    }

    private func mind(_ m: MindJob, _ work: URL, _ label: String, _ a: Double, _ b: Double, onText: (@Sendable (String) -> Void)? = nil) async throws -> Data {
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let i = work.appending(path: "mind-\(UUID().uuidString).json"), o = i.appendingPathExtension("out")
        defer { try? FileManager.default.removeItem(at: i); try? FileManager.default.removeItem(at: o) }
        try JSONEncoder().encode(m).write(to: i)
        let rep = report(label, a, b)
        try await MindHost.shared.run(job: i, out: o, model: m.model) { s in
            if let t = s.text { onText?(t) }
            if s.stage != "load", let p = s.progress { rep(p) }
        }
        return try Data(contentsOf: o)
    }

    private func summarize(_ id: UUID) async throws {
        guard let r = store.record(id), let t = store.transcript(id) else { return }
        show(L("Özetleniyor", "Summarising"), 0.8)
        let notes = r.notes.map(\.text).joined(separator: "\n")
        let lang = prefs.summaryLanguage == "same" ? nil : prefs.summaryLanguage
        let s: Summary
        if prefs.mind == .cloud {
            guard let b = CloudBrain.configured() else { throw Sound.Failure(L("Bulut özet için adres, model ve anahtar gerekli (Ayarlar → Motorlar).", "Cloud summaries need an address, a model and a key (Settings → Engines).")) }
            s = try await Thinker(b, outputLanguage: lang).summarize(t, notes: notes, progress: report(L("Özetleniyor", "Summarising"), 0.8, 1))
        } else {
            var m = MindJob(mode: .summarize, transcript: t, model: try brain())
            m.notes = notes; m.outputLanguage = lang; m.context = prefs.reach > 0 ? prefs.reach : nil
            s = try JSONDecoder().decode(Summary.self, from: try await mind(m, store.file(id, "work"), L("Özetleniyor", "Summarising"), 0.8, 1))
        }
        store.set(s, id)
        store.update(id) { if !$0.named { $0.title = s.title } }
    }

    private func brain() throws -> String {
        guard let e = ModelRoom.shared.current(.mind) else { throw Sound.Failure(L("Dil modeli yok. Ayarlar → Modeller'den indir ya da Motorlar'da başka bir yol seç.", "No language model. Download one in Settings → Models or pick another option in Engines.")) }
        return ModelRoom.shared.path(e)
    }

    /// Kayda soru sor. Kuyruktan bağımsızdır ama yerel model aynı anda iki kez yüklenmez.
    func ask(_ q: String, _ id: UUID, onText: @escaping @Sendable (String) -> Void) async throws {
        guard let t = store.transcript(id) else { return }
        if prefs.mind == .cloud, let b = CloudBrain.configured() { _ = try await Thinker(b).answer(q, t, onText: onText); return }
        guard prefs.mind != .off else { throw Sound.Failure(L("Özet ve soru kapalı. Ayarlar → Motorlar'dan açabilirsin.", "Summaries and questions are off. Turn them on in Settings → Engines.")) }
        guard current == nil, !paused else { throw Sound.Failure(L("Şu an başka bir kayıt işleniyor; bitince sor.", "Another recording is being processed; ask when it's done.")) }
        var m = MindJob(mode: .ask, transcript: t, model: try brain()); m.question = q; m.context = prefs.reach > 0 ? prefs.reach : nil
        let w = FileManager.default.temporaryDirectory.appending(path: "shitsuji-ask")
        _ = try await mind(m, w, "", 0, 1, onText: onText)
    }

    /// Transkripti baştan çıkar (ör. konuşmacı sayısı ya da motor değişince).
    func redo(_ id: UUID) { store.update(id) { $0.stage = .recorded }; enqueue(id) }

    /// Yarım kalanları toparla: çökme ya da elektrik kesintisinden sonra bant hâlâ okunur.
    func recover() {
        for r in store.records where store.has(r.id, "tape.caf") {
            if r.duration == 0 { store.update(r.id) { $0.duration = Tape.seconds(store.file(r.id, "tape.caf")) } }
            enqueue(r.id, prefs.after)
        }
        if prefs.after != .keep { for r in store.records where r.stage == .recorded && !r.imported && r.problem == nil { enqueue(r.id, prefs.after) } }
    }
}

/// Doğrulanmış önerileri transkripte işler; ilk duyulan hâli saklar.
enum Mender {
    /// Sesin öneriye en az bu kadar destek vermesi gerekir (log-olasılık farkı). Ölçülen: yanlış öneriler −6 ve altı, doğrular −1,9 ve üstü.
    static let bar = -2.0
    static func apply(_ d: [Doubt], to t: Transcript) -> Transcript {
        var t = t
        for x in d {
            guard let s = x.support, s > bar, let i = t.utterances.firstIndex(where: { $0.id == x.utterance }) else { continue }
            let h = Sounding.words(x.heard), w = t.utterances[i].words.map { Sounding.words($0.t).joined() }
            guard !h.isEmpty, w.count >= h.count,
                  let a = (0...(w.count - h.count)).first(where: { Array(w[$0..<($0 + h.count)]) == h }) else { continue }
            let old = Array(t.utterances[i].words[a..<(a + h.count)])
            let was = old.map(\.t).joined().trimmingCharacters(in: .whitespaces)
            let tail = was.last.map { ".,?!".contains($0) ? String($0) : "" } ?? ""
            let new = Word(t: " " + x.proposed.trimmingCharacters(in: CharacterSet(charactersIn: ".,?! ")) + tail, s: old.first!.s, e: old.last!.e, p: 0.9, was: was)
            t.utterances[i].words.replaceSubrange(a..<(a + h.count), with: [new])
        }
        return t
    }
}
