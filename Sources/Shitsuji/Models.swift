import Foundation
import Kit
import Observation

/// Bu Mac'te çalışabilen bir model. İndirilebilir, kaldırılabilir, yeniden indirilebilir.
struct Engine: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case ears, mind }
    struct Piece: Codable, Hashable { var link: String; var bytes: Int64; var file: String { link.split(separator: "/").last.map { String($0).removingPercentEncoding ?? String($0) } ?? link } }
    var id: String, kind: Kind, name: String, note = ""
    var pieces: [Piece] = []
    /// Kullanıcının kendi dosyası: olduğu yerden okunur, kopyalanmaz, silinmez.
    var local: String?
    var localBytes: Int64?
    var bytes: Int64 { local == nil ? pieces.reduce(0) { $0 + $1.bytes } : localBytes ?? 0 }

    private static func hf(_ kind: Kind, _ name: String, _ note: String, _ repo: String, _ files: [(String, Int64)]) -> Engine {
        let p = files.map { Piece(link: Hub.link(repo, $0.0).absoluteString, bytes: $0.1) }
        return Engine(id: p[0].file, kind: kind, name: name, note: note, pieces: p)
    }
    private static let w = "ggerganov/whisper.cpp"
    static let voice = Piece(link: "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v6.2.0.bin", bytes: 885_098)
    static var catalog: [Engine] { [
        hf(.ears, "Whisper Turbo", L("Hızlı ve isabetli; çoğu Mac için doğru seçim", "Fast and accurate; the right choice for most Macs"), w, [("ggml-large-v3-turbo-q8_0.bin", 874_188_075)]),
        hf(.ears, L("Whisper Turbo, küçük", "Whisper Turbo, small"), L("Az yer kaplar, biraz daha çok yanılır", "Takes less space, makes a few more mistakes"), w, [("ggml-large-v3-turbo-q5_0.bin", 574_041_195)]),
        hf(.ears, "Whisper Large", L("Daha yavaş, zor sesde daha dikkatli", "Slower, more careful with difficult audio"), w, [("ggml-large-v3-q5_0.bin", 1_081_140_203)]),
        hf(.ears, L("Whisper Large, tam", "Whisper Large, full"), L("Sıkıştırılmamış; güçlü Mac'ler için", "Uncompressed; for powerful Macs"), w, [("ggml-large-v3.bin", 3_095_033_483)]),
        hf(.mind, "Qwen3.5 4B", L("8 GB bellekli Mac'ler için", "For Macs with 8 GB of memory"), "unsloth/Qwen3.5-4B-GGUF", [("Qwen3.5-4B-Q4_K_M.gguf", 2_740_937_888)]),
        hf(.mind, "Qwen3.5 9B", L("Shitsuji bununla ayarlandı", "Shitsuji was tuned with this one"), "unsloth/Qwen3.5-9B-GGUF", [("Qwen3.5-9B-Q4_K_M.gguf", 5_680_522_464)]),
        hf(.mind, "Gemma 4 12B", L("Google'ın orta boy modeli", "Google's mid-size model"), "unsloth/gemma-4-12b-it-GGUF", [("gemma-4-12b-it-Q4_K_M.gguf", 7_121_861_440)]),
        hf(.mind, "Qwen3.6 27B", L("Daha dikkatli, daha yavaş", "More careful, slower"), "unsloth/Qwen3.6-27B-GGUF", [("Qwen3.6-27B-Q4_K_M.gguf", 16_817_244_384)]),
        hf(.mind, "Qwen3.6 35B", L("Büyük ama hızlı: her kelimede bir parçası çalışır", "Large but fast: only part of it runs for each word"), "unsloth/Qwen3.6-35B-A3B-GGUF", [("Qwen3.6-35B-A3B-UD-Q4_K_M.gguf", 22_134_528_992)]),
        hf(.mind, "Qwen4 35B", L("Aralık 2026'nın yenisi; Mac Studio boyu", "New in December 2026; Mac Studio size"), "unsloth/Qwen4-35B-A3B-GGUF",
           [("UD-Q4_K_M/Qwen4-35B-A3B-UD-Q4_K_M-00001-of-00002.gguf", 23_664_328_800), ("UD-Q4_K_M/Qwen4-35B-A3B-UD-Q4_K_M-00002-of-00002.gguf", 11_520_258_240)]),
        hf(.mind, "Qwen3.5 122B", L("128 GB ve üstü bellek için", "For 128 GB of memory and up"), "unsloth/Qwen3.5-122B-A10B-GGUF",
           [("Q4_K_M/Qwen3.5-122B-A10B-Q4_K_M-00001-of-00003.gguf", 10_943_552), ("Q4_K_M/Qwen3.5-122B-A10B-Q4_K_M-00002-of-00003.gguf", 49_968_146_912), ("Q4_K_M/Qwen3.5-122B-A10B-Q4_K_M-00003-of-00003.gguf", 26_557_874_144)]),
    ] }
}

/// Modellerin durduğu yer. İndirme ayar penceresi kapansa da sürer; yarım dosya diskte kaldığından uygulama kapansa da kaldığı yerden devam eder.
@MainActor @Observable
final class ModelRoom {
    static let shared = ModelRoom()
    struct Load: Equatable { var done: Int64; var total: Int64; var speed: Double = 0; var running = true; var failure: String? }
    private(set) var here: Set<String> = []
    private(set) var loads: [String: Load] = [:]
    private(set) var own: [Engine] = []
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    private let root = Store.shared.models, fm = FileManager.default
    private var book: URL { Store.shared.root.appending(path: "engines.json") }
    static let memory = ProcessInfo.processInfo.physicalMemory

    init() {
        own = (try? Data(contentsOf: Store.shared.root.appending(path: "engines.json"))).flatMap { try? JSONDecoder().decode([Engine].self, from: $0) } ?? []
        refresh()
    }

    func all(_ k: Engine.Kind) -> [Engine] { (Engine.catalog + own).filter { $0.kind == k } }
    func engine(_ id: String) -> Engine? { (Engine.catalog + own).first { $0.id == id } }
    func ready(_ k: Engine.Kind) -> [Engine] { all(k).filter { here.contains($0.id) } }
    /// Seçili model yoksa elde olan ilki: kullanıcı başka birini indirip eskisini sildiyse ayar aramasın.
    func current(_ k: Engine.Kind) -> Engine? {
        let id = k == .ears ? Prefs.shared.earModel : Prefs.shared.mindModel
        return ready(k).first { $0.id == id } ?? ready(k).last { Hub.fits($0.bytes, memory: Self.memory) } ?? ready(k).first
    }
    func path(_ e: Engine) -> String { e.local ?? root.appending(path: e.pieces[0].file).path }
    var used: Int64 { (Engine.catalog + own).filter { $0.local == nil && here.contains($0.id) }.reduce(0) { $0 + $1.bytes } }

    private func size(_ u: URL) -> Int64? { ((try? fm.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.int64Value }
    private func part(_ p: Engine.Piece) -> URL { root.appending(path: p.file + ".part") }
    private func whole(_ p: Engine.Piece) -> Bool { fm.fileExists(atPath: root.appending(path: p.file).path) }
    private func done(_ e: Engine) -> Int64 { e.pieces.reduce(0) { $0 + (whole($1) ? $1.bytes : size(part($1)) ?? 0) } }

    func refresh() {
        var h = Set<String>()
        for e in Engine.catalog + own {
            if let l = e.local { if fm.fileExists(atPath: l) { h.insert(e.id) } }
            else if e.pieces.allSatisfy(whole) { h.insert(e.id) }
            else if tasks[e.id] == nil {
                let d = done(e)
                if d > 0 { loads[e.id] = Load(done: d, total: e.bytes, running: false, failure: loads[e.id]?.failure) } else if loads[e.id]?.failure == nil { loads[e.id] = nil }
            }
        }
        if h != here { here = h }
    }

    // MARK: indirme

    func download(_ e: Engine) {
        guard tasks[e.id] == nil, e.local == nil else { return }
        let free = (try? root.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max
        let left = e.bytes - done(e)
        guard free > left + 2_000_000_000 else {
            loads[e.id] = Load(done: done(e), total: e.bytes, running: false, failure: L("Diskte yer yok: \(left.gb) gerekiyor, \(free.gb) boş.", "Not enough disk space: needs \(left.gb), \(free.gb) free.")); return
        }
        loads[e.id] = Load(done: done(e), total: e.bytes)
        tasks[e.id] = Task {
            var failure: String?
            do {
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                for p in e.pieces where !whole(p) {
                    let before = done(e) - (size(part(p)) ?? 0), began = Date(), had = size(part(p)) ?? 0, id = e.id
                    try await fetch(p) { n in
                        Task { @MainActor in
                            guard self.loads[id]?.running == true else { return }
                            self.loads[id]?.done = before + n; self.loads[id]?.speed = Double(n - had) / max(0.5, Date().timeIntervalSince(began))
                        }
                    }
                }
                if e.kind == .ears { try await companions() }
            } catch is CancellationError {} catch let x as URLError where x.code == .cancelled {} catch { failure = error.localizedDescription }
            tasks[e.id] = nil; loads[e.id] = nil
            if let failure { loads[e.id] = Load(done: done(e), total: e.bytes, running: false, failure: failure) }
            refresh()
        }
    }
    private func fetch(_ p: Engine.Piece, on: @escaping @Sendable (Int64) -> Void) async throws {
        try await Fetch(to: part(p), on: on).run(URL(string: p.link)!)
        let got = size(part(p)) ?? 0
        guard p.bytes == 0 || got == p.bytes else {
            if got > p.bytes { try? fm.removeItem(at: part(p)) }
            throw Sound.Failure(L("Dosya beklenen boyda gelmedi; yeniden dene.", "The file didn't arrive at the expected size; try again."))
        }
        try fm.moveItem(at: part(p), to: root.appending(path: p.file))
    }

    @ObservationIgnored private var escort: Task<Void, Error>?
    /// Her dinleme modelinin yanında gereken iki küçük model: ses algılama (şart) ve konuşmacı ayırma (inmezse kayıt yine yazıya dökülür).
    func companions() async throws {
        if let escort { return try await escort.value }
        let t = Task {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            if !whole(Engine.voice) { try await fetch(Engine.voice) { _ in } }
            let f = fm.temporaryDirectory.appending(path: "shitsuji-prepare-\(UUID().uuidString).json")
            defer { try? fm.removeItem(at: f) }
            var j = EarJob(work: fm.temporaryDirectory.path, models: root.path); j.mode = .prepare
            try JSONEncoder().encode(j).write(to: f)
            do { try await Helper().run("Ear", [f.path]) { _ in } } catch { NSLog("Shitsuji: konuşmacı modeli hazırlanamadı: \(error.localizedDescription)") }
        }
        escort = t; defer { escort = nil }
        try await t.value
    }
    func pause(_ e: Engine) { loads[e.id]?.running = false; tasks[e.id]?.cancel() }

    /// Yeri boşaltır. Kendi dosyanı eklediysen dosyaya dokunulmaz.
    func remove(_ e: Engine) {
        MindHost.shared.forget(path(e))
        let t = tasks[e.id]; t?.cancel()
        Task {
            await t?.value
            if e.local == nil { for p in e.pieces { try? fm.removeItem(at: root.appending(path: p.file)); try? fm.removeItem(at: part(p)) } }
            loads[e.id] = nil; refresh()
        }
    }

    // MARK: kendi modelin

    func isOwn(_ e: Engine) -> Bool { own.contains { $0.id == e.id } }
    func put(_ e: Engine) { own.append(e); keep() }
    private func keep() { try? JSONEncoder().encode(own).write(to: book, options: .atomic); refresh() }
    func forget(_ e: Engine) { remove(e); own.removeAll { $0.id == e.id }; keep() }
    func add(file u: URL, _ k: Engine.Kind) throws {
        let head = (try? FileHandle(forReadingFrom: u))?.readData(ofLength: 4) ?? Data()
        guard k == .mind ? head == Data("GGUF".utf8) : head == Data("lmgg".utf8) else { throw Sound.Failure(k == .mind ? L("Bu bir GGUF modeli değil.", "This isn't a GGUF model.") : L("Bu bir whisper.cpp (ggml) modeli değil.", "This isn't a whisper.cpp (ggml) model.")) }
        guard engine(u.path) == nil else { return }
        // Parçalı modelin ilk dosyası seçilir; ötekiler yanında durur.
        let base = u.deletingPathExtension().lastPathComponent, key = base.replacingOccurrences(of: #"-\d{5}-of-"#, with: "-#-of-", options: .regularExpression)
        guard key == base || base.contains("-00001-of-") else { throw Sound.Failure(L("Parçalı modelin ilk dosyasını seç (00001-of-…).", "Choose the first file of a split model (00001-of-…).")) }
        let sizes = key == base ? [size(u) ?? 0] : ((try? fm.contentsOfDirectory(at: u.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.deletingPathExtension().lastPathComponent.replacingOccurrences(of: #"-\d{5}-of-"#, with: "-#-of-", options: .regularExpression) == key }.map { size($0) ?? 0 }
        own.append(Engine(id: u.path, kind: k, name: base.replacingOccurrences(of: #"-00001-of-\d+"#, with: "", options: .regularExpression), note: L("Kendi dosyan", "Your own file"), local: u.path, localBytes: sizes.reduce(0, +))); keep()
        if k == .ears { Task { try? await companions() } }
    }
    func add(_ v: Hub.Variant, from repo: String) {
        let per = v.files.count == 1 ? v.bytes : 0
        let e = Engine(id: v.files[0].split(separator: "/").last.map(String.init) ?? v.files[0], kind: .mind, name: v.name, note: repo, pieces: v.files.map { Engine.Piece(link: Hub.link(repo, $0).absoluteString, bytes: sizes[repo + $0] ?? per) })
        if engine(e.id) == nil { put(e) }
        if let e = engine(e.id) { download(e) }
    }
    @ObservationIgnored private var sizes: [String: Int64] = [:]
    /// Depodaki modeller.
    func look(_ repo: String) async throws -> [Hub.Variant] {
        struct F: Decodable { var path: String; var size: Int64? }
        let (d, r) = try await URLSession.shared.data(from: URL(string: "https://huggingface.co/api/models/\(repo)/tree/main?recursive=true")!)
        switch (r as? HTTPURLResponse)?.statusCode { case 200: break; case 401, 403: throw Sound.Failure(L("Bu depo izin istiyor.", "This repository needs permission.")); case 404: throw Sound.Failure(L("Böyle bir depo yok.", "There is no such repository.")); default: throw Sound.Failure(L("Hugging Face yanıt vermedi.", "Hugging Face didn't answer.")) }
        let f = try JSONDecoder().decode([F].self, from: d)
        for x in f { sizes[repo + x.path] = x.size ?? 0 }
        let v = Hub.variants(f.map { ($0.path, $0.size ?? 0) })
        guard !v.isEmpty else { throw Sound.Failure(L("Depoda GGUF modeli yok. Aynı modelin adı “-GGUF” ile biten deposunu dene.", "No GGUF model in this repository. Try the one for the same model that ends in “-GGUF”.")) }
        return v
    }
}

extension Int64 {
    var gb: String { self < 50_000_000 ? (Double(self) / 1e6).formatted(.number.precision(.fractionLength(0...1)).locale(Lang.locale)) + " MB" : (Double(self) / 1e9).formatted(.number.precision(.fractionLength(1)).locale(Lang.locale)) + " GB" }
}

/// Dosyayı parça dosyasının sonuna ekleyerek indirir.
private final class Fetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let to: URL, on: @Sendable (Int64) -> Void
    private var k: CheckedContinuation<Void, Error>?, file: FileHandle?, count: Int64 = 0, told = Date.distantPast, failure: Error?
    init(to: URL, on: @escaping @Sendable (Int64) -> Void) { self.to = to; self.on = on }
    func run(_ u: URL) async throws {
        if !FileManager.default.fileExists(atPath: to.path) { FileManager.default.createFile(atPath: to.path, contents: nil) }
        let f = try FileHandle(forWritingTo: to); file = f; count = Int64(try f.seekToEnd())
        defer { try? f.close() }
        var r = URLRequest(url: u); r.timeoutInterval = 60; r.cachePolicy = .reloadIgnoringLocalCacheData
        if count > 0 { r.setValue("bytes=\(count)-", forHTTPHeaderField: "Range") }
        let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil), t = s.dataTask(with: r)
        defer { s.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { k in self.k = k; t.resume() }
        } onCancel: { t.cancel() }
    }
    func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive r: URLResponse, completionHandler h: @escaping (URLSession.ResponseDisposition) -> Void) {
        switch (r as? HTTPURLResponse)?.statusCode ?? 0 {
        case 206: h(.allow)
        case 200: do { try file?.truncate(atOffset: 0); count = 0; h(.allow) } catch { failure = error; h(.cancel) }
        case 416: h(.cancel); failure = nil; finish(nil)              // dosyanın tamamı zaten burada
        case let c: failure = Sound.Failure(L("İndirilemedi (sunucu yanıtı \(c)).", "Download failed (server said \(c)).")); h(.cancel)
        }
    }
    func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive d: Data) {
        do { try file?.write(contentsOf: d); count += Int64(d.count) } catch { failure = error; t.cancel(); return }
        if Date().timeIntervalSince(told) > 0.3 { told = Date(); on(count) }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) { finish(failure ?? e) }
    private func finish(_ e: Error?) { if let e { k?.resume(throwing: e) } else { k?.resume() }; k = nil }
}

// MARK: çalışan model

/// Dil modelini tutan süreç. İlk işte açılır; ayarda seçilen süre boş kalınca ya da elle durdurulunca belleği bırakır.
@MainActor @Observable
final class MindHost {
    static let shared = MindHost()
    enum State: Equatable { case off, waking, busy, idle }
    private(set) var state = State.off
    private(set) var model: String?
    private(set) var memory: Int64 = 0
    @ObservationIgnored private var proc: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var pending: CheckedContinuation<Void, Error>?
    @ObservationIgnored private var listener: (@Sendable (Signal) -> Void)?
    @ObservationIgnored private var line: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var taken = false
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var clock: Task<Void, Never>?

    func run(job: URL, out: URL, model m: String, onSignal: @escaping @Sendable (Signal) -> Void) async throws {
        while taken { await withCheckedContinuation { line.append($0) } }
        taken = true; clock?.cancel()
        defer { taken = false; if !line.isEmpty { line.removeFirst().resume() } }
        while stopping, proc != nil { try await Task.sleep(for: .milliseconds(40)) }        // kapanmakta olana iş verme
        try Task.checkCancellation()
        if proc?.isRunning != true { try open() }
        if model != m { model = m; state = .waking } else { state = .busy }
        listener = onSignal
        let order = try JSONEncoder().encode(["job": job.path, "out": out.path]) + Data([10])
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
                    pending = k
                    do { try input!.write(contentsOf: order) } catch { settle(Helper.Crash()) }
                }
            } onCancel: { Task { @MainActor in self.stop() } }
        } catch { rest(); throw error }
        rest()
    }

    private func settle(_ e: Error?) { let k = pending; pending = nil; listener = nil; if let e { k?.resume(throwing: e) } else { k?.resume() } }

    private func open() throws {
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = Helper.url("Mind"); p.environment = Lang.environment; p.arguments = ["serve"]; p.qualityOfService = .userInitiated
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        // Süreç ölmüşken yazmak uygulamayı düşürmesin.
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try p.run()
        proc = p; input = i.fileHandleForWriting; stopping = false; model = nil
        Thread.detachNewThread {
            var buf = Data()
            while true {
                let d = o.fileHandleForReading.availableData
                if d.isEmpty { break }
                buf.append(d)
                while let nl = buf.firstIndex(of: 10) {
                    if let s = try? JSONDecoder().decode(Signal.self, from: buf[buf.startIndex..<nl]) { DispatchQueue.main.async { MainActor.assumeIsolated { self.hear(s, p) } } }
                    buf.removeSubrange(buf.startIndex...nl)
                }
            }
            p.waitUntilExit()
            DispatchQueue.main.async { MainActor.assumeIsolated { self.ended(p) } }
        }
    }
    private func hear(_ s: Signal, _ p: Process) {
        guard p === proc else { return }
        if s.done == true { settle(nil); return }
        if let e = s.error { model = nil; settle(Sound.Failure(e)); return }      // açılamayan model yüklü sayılmaz
        if s.stage != "load" { state = .busy }
        listener?(s)
    }
    private func ended(_ p: Process) {
        guard p === proc else { return }
        proc = nil; input = nil; model = nil; state = .off; memory = 0
        settle(stopping ? CancellationError() : Helper.Crash())
    }

    /// İş bitti: ayara göre belleği hemen bırak ya da bir süre bekle.
    private func rest() {
        guard let p = proc, p.isRunning else { return }
        state = .idle; measure()
        let m = Prefs.shared.linger
        if m == 0 || model == nil { stop(); return }
        guard m > 0 else { return }
        clock?.cancel()
        clock = Task { try? await Task.sleep(for: .seconds(m * 60)); if !Task.isCancelled, state == .idle { stop() } }
    }
    func measure() {
        guard let p = proc, p.isRunning else { return }
        var r = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(p.processIdentifier, RUSAGE_INFO_V4, $0) } }
        if ok == 0 { memory = Int64(max(r.ri_phys_footprint, r.ri_resident_size)) }
    }
    func stop() { clock?.cancel(); guard let proc else { return }; stopping = true; proc.terminate() }
    func forget(_ path: String) { if model == path { stop() } }

    /// Modeli bir cümleyle dener: çalışıyor mu, bu Mac'te ne hızda?
    func probe(_ path: String) async throws -> Probe {
        let d = FileManager.default.temporaryDirectory, i = d.appending(path: "probe-\(UUID().uuidString).json"), o = i.appendingPathExtension("out")
        defer { try? FileManager.default.removeItem(at: i); try? FileManager.default.removeItem(at: o) }
        try JSONEncoder().encode(MindJob(mode: .probe, transcript: Transcript(language: "tr", engine: "", speakers: [], utterances: []), model: path)).write(to: i)
        try await run(job: i, out: o, model: path) { _ in }
        return try JSONDecoder().decode(Probe.self, from: Data(contentsOf: o))
    }
}
