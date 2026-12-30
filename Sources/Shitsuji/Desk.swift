import AVFoundation
import AppKit
import Kit
import Observation

/// Süren kayıt.
@MainActor @Observable
final class Desk {
    static let shared = Desk()
    private(set) var id: UUID?
    private(set) var elapsed: Double = 0
    private(set) var mic: Double = 0
    private(set) var system: Double = 0
    private(set) var trace = Profile()
    private(set) var micName = ""
    private(set) var deaf = false
    var muted = false { didSet { rec.muted = muted } }
    var title = ""
    var room = false
    var project: String? { didSet { if let id { Store.shared.update(id) { $0.project = self.project } } } }
    var notes: [Note] = []
    var problem: String?
    private let rec = Recorder()
    private var timer: Timer?
    private var awake: NSObjectProtocol?
    private var peak: (Float, Float) = (0, 0)
    private var ticks = 0

    var recording: Bool { id != nil }

    func toggle() { if recording { finish() } else { start() } }

    /// Proje sayfasından başlatılan kayıt o projeye girer.
    @ObservationIgnored private var aim: String?
    func start(in p: String? = nil) {
        aim = p
        guard id == nil else { return }
        problem = nil
        Task {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
            begin()
        }
    }

    private func begin() {
        guard id == nil else { return }
        let free = (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max
        guard free > 1_500_000_000 else { problem = L("Diskte 1,5 GB'tan az yer var; kayıt başlatılmadı.", "Less than 1.5 GB free on disk, so recording didn't start."); return }
        var new = Record(); new.project = aim
        let store = Store.shared
        do {
            store.save(new)
            rec.onFailure = { m in Task { @MainActor in Desk.shared.problem = m; Desk.shared.finish() } }
            rec.muted = false
            try rec.start(to: store.file(new.id, "tape.caf"))
        } catch {
            store.delete(new.id); problem = error.localizedDescription; return
        }
        muted = false; title = ""; notes = []; room = false; project = aim; aim = nil; trace = Profile(); elapsed = 0; ticks = 0
        micName = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? (HAL.micName() ?? L("Mikrofon yok", "No microphone")) : L("Mikrofon izni yok", "No microphone permission")
        id = new.id
        Pipeline.shared.paused = true
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: L("Ses kaydı", "Audio recording"))
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in Task { @MainActor in Desk.shared.tick() } }
    }

    private func tick() {
        guard id != nil else { return }
        let l = rec.levels
        peak = (max(peak.0, l.mic), max(peak.1, l.system))
        mic = max(Double(Profile.level(l.mic)) / 255, mic * 0.75); system = max(Double(Profile.level(l.system)) / 255, system * 0.75)
        ticks += 1
        if ticks % 5 == 0 {
            elapsed = rec.elapsed
            while Double(trace.mic.count + 1) * Profile.step < elapsed { trace.mic.append(0); trace.system.append(0) }      // aygıt beklenen boşluk
            if Double(trace.mic.count) * Profile.step < elapsed { trace.mic.append(Profile.level(peak.0)); trace.system.append(Profile.level(peak.1)) }
            peak = (0, 0)
            deaf = rec.systemSilentWhileOthersPlay && elapsed > 12
            if ticks % 50 == 0 { micName = HAL.micName() ?? micName }
        }
    }

    func note(_ s: String) {
        let s = s.trimmingCharacters(in: .whitespacesAndNewlines); guard !s.isEmpty else { return }
        notes.append(Note(at: elapsed, text: s))
        if let id { Store.shared.update(id) { $0.notes = self.notes } }        // uygulama düşse de not kalır
    }

    @discardableResult
    func finish() -> UUID? {
        guard let id else { return nil }
        timer?.invalidate(); timer = nil
        let seconds = rec.stop()
        self.id = nil; mic = 0; system = 0
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        let t = title.trimmingCharacters(in: .whitespaces)
        Store.shared.update(id) { r in
            r.duration = seconds; r.notes = self.notes; r.room = self.room; r.project = self.project
            r.named = !t.isEmpty; r.title = t
        }
        Store.shared.set(trace, id)
        if seconds >= 3 { Pipeline.shared.enqueue(id, Prefs.shared.after) }
        else { Store.shared.update(id) { $0.problem = L("Kayıt çok kısa.", "The recording is too short."); $0.stage = .failed } }
        Pipeline.shared.paused = false
        return id
    }

    /// Canlı kilim: hangi kanal baskınsa o iplik.
    func cloth(columns: Int, rows: Int) -> Cloth {
        let n = trace.mic.count; guard n > 1 else { return Cloth() }
        var u: [Utterance] = []
        for i in 0..<n {
            let m = trace.mic[i], s = trace.system[i]
            guard max(m, s) > 70 else { continue }
            let who = Profile.mine(Double(m) / 255, Double(s) / 255) ? "me" : "s1", a = Double(i) * Profile.step
            if let l = u.last, l.speaker == who, a - l.end < 0.6 { u[u.count - 1].words[0].e = a + Profile.step }
            else { u.append(Utterance(id: i, speaker: who, channel: who == "me" ? .mic : .system, words: [Word(t: "", s: a, e: a + Profile.step, p: 1)])) }
        }
        let t = Transcript(language: "", engine: "", speakers: [Person(id: "me", name: ""), Person(id: "s1", name: "")], utterances: u)
        return Cloth.weave(t, trace, duration: Double(n) * Profile.step, columns: min(columns, n), rows: rows)
    }
}

/// Dinleme. Hazırlanmış tek dosya yoksa kanalları birlikte çalar.
@MainActor @Observable
final class Player {
    private(set) var time: Double = 0
    private(set) var playing = false
    var rate: Float = 1 { didSet { for p in players { p.rate = rate } } }
    private var players: [AVAudioPlayer] = []
    private var timer: Timer?
    private var stopAt: Double?

    func load(_ id: UUID) {
        stop(); let s = Store.shared
        let names = s.has(id, "play.m4a") ? ["play.m4a"] : s.has(id, "audio.m4a") ? ["audio.m4a"] : ["mic.m4a", "system.m4a"]
        players = names.compactMap { try? AVAudioPlayer(contentsOf: s.file(id, $0)) }
        for p in players { p.enableRate = true; p.prepareToPlay(); p.rate = rate }
    }
    var ready: Bool { !players.isEmpty }
    func seek(_ t: Double) { time = t; for p in players { p.currentTime = min(t, max(0, p.duration - 0.05)) } }
    func play(from t: Double? = nil, to e: Double? = nil) {
        if let t { seek(t) }
        stopAt = e
        guard let d = players.first?.deviceCurrentTime else { return }
        for p in players { p.play(atTime: d + 0.03) }
        playing = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 15, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
    }
    func pause() { for p in players { p.pause() }; playing = false; timer?.invalidate(); timer = nil }
    func toggle() { playing ? pause() : play() }
    func stop() { pause(); players = []; time = 0 }
    private func tick() {
        guard let p = players.max(by: { $0.duration < $1.duration }) else { return }
        if !p.isPlaying, playing { pause(); return }
        time = p.currentTime
        if let e = stopAt, time >= e { pause(); stopAt = nil }
    }
}
