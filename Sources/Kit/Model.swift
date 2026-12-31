import Foundation

/// Kayıt dosyasındaki iki kanal. Hangi sesin nereden geldiği hiçbir zaman tahmin edilmez.
public enum Channel: String, Codable, Sendable { case mic, system }

public struct Word: Codable, Hashable, Sendable {
    public var t: String            // baştaki boşluk dahil
    public var s: Double
    public var e: Double
    public var p: Float             // tanıma güveni 0…1
    /// Bağlamdan düzeltildiyse ilk duyulan hâli.
    public var was: String?
    public init(t: String, s: Double, e: Double, p: Float, was: String? = nil) {
        self.t = t; self.s = s; self.e = e; self.p = p; self.was = was
    }
}

/// Tek konuşmacının kesintisiz sözü.
public struct Utterance: Codable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var speaker: String
    public var channel: Channel
    public var words: [Word]
    /// Kullanıcı elle düzelttiyse gösterilecek metin.
    public var edited: String?
    public init(id: Int, speaker: String, channel: Channel, words: [Word], edited: String? = nil) {
        self.id = id; self.speaker = speaker; self.channel = channel; self.words = words; self.edited = edited
    }
    public var start: Double { words.first?.s ?? 0 }
    public var end: Double { words.last?.e ?? start }
    public var text: String {
        edited ?? words.map(\.t).joined().trimmingCharacters(in: .whitespaces)
    }
}

public struct Person: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Ad verilmemiş konuşmacının numaralı adı seçili dilde görünür.
    public var unnamed: Bool { name.hasPrefix("Konuşmacı ") || name.hasPrefix("Speaker ") }
    public var label: String { unnamed ? L("Konuşmacı ", "Speaker ") + name.drop { $0 != " " }.dropFirst() : name }
    /// Ses izi: aynı kişi sonraki kayıtta kendiliğinden tanınsın diye.
    public var voice: [Float]?
    /// Ad ses izinden geldiyse true; kullanıcı onaylayınca false.
    public var guessed: Bool?
    public init(id: String, name: String, voice: [Float]? = nil, guessed: Bool? = nil) {
        self.id = id; self.name = name; self.voice = voice; self.guessed = guessed
    }
}

public struct Transcript: Codable, Sendable {
    public var language: String
    public var engine: String
    public var speakers: [Person]
    public var utterances: [Utterance]
    /// Konuşmacı modeli çalışamadıysa true: karşı taraftaki herkes tek kişi görünür.
    public var unsplit: Bool?
    public init(language: String, engine: String, speakers: [Person], utterances: [Utterance]) {
        self.language = language; self.engine = engine; self.speakers = speakers; self.utterances = utterances
    }
    public func name(of id: String) -> String { speakers.first { $0.id == id }?.label ?? id }
}

/// Özetteki her madde, dayandığı sözlere (utterance id) bağlıdır.
public struct Point: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var text: String
    public var evidence: [Int]
    public var owner: String?
    public var due: String?
    public var done: Bool?
    public init(text: String, evidence: [Int], owner: String? = nil, due: String? = nil) {
        self.text = text; self.evidence = evidence; self.owner = owner; self.due = due
    }
}

public struct Chapter: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var title: String
    public var gist: String
    public var from: Int            // ilk sözün id'si
    public init(title: String, gist: String, from: Int) { self.title = title; self.gist = gist; self.from = from }
}

public struct Summary: Codable, Sendable {
    public var title: String
    public var gist: String
    public var chapters: [Chapter]
    public var decisions: [Point]
    public var actions: [Point]
    public var questions: [Point]
    public var engine: String
    public init(title: String, gist: String, chapters: [Chapter], decisions: [Point],
                actions: [Point], questions: [Point], engine: String) {
        self.title = title; self.gist = gist; self.chapters = chapters; self.decisions = decisions
        self.actions = actions; self.questions = questions; self.engine = engine
    }
}

// MARK: - Süreçler arası iş tanımı

/// Uygulama işi JSON dosyası olarak yazar, yardımcı süreç stdout'a satır satır ilerleme basar.
public struct EarJob: Codable, Sendable {
    /// prepare: konuşmacı modelini indirir; kayıt gerekmez.
    public enum Mode: String, Codable, Sendable { case transcribe, verify, clean, prepare }
    public var mode: Mode = .transcribe
    /// Stereo dosya (sol mikrofon, sağ sistem) ya da ayrı iki dosya.
    public var stereo: String?
    public var mic: String?
    public var system: String?
    public var work: String                 // ara dosyalar + çıktı klasörü
    public var models: String
    public var whisper: String = "ggml-large-v3-turbo-q8_0.bin"
    public var language: String = "auto"
    public var glossary: [String] = []
    /// Odada mikrofon başında birden çok kişi var mı?
    public var room: Bool = false
    public var speakers: Int?
    public var voices: [Person] = []
    public var myName: String = "Ben"
    /// verify: sesi yeniden dinlenecek öneriler.
    public var doubts: [Doubt] = []
    public init(work: String, models: String) { self.work = work; self.models = models }
}

/// "Burada X yazıyor ama bağlama göre Y olmalı" önerisi.
public struct Doubt: Codable, Sendable {
    public var utterance: Int
    public var heard: String
    public var proposed: String
    /// Ses, öneriyi ne kadar destekliyor? (log-olasılık farkı; verify doldurur)
    public var support: Double?
    public init(utterance: Int, heard: String, proposed: String) {
        self.utterance = utterance; self.heard = heard; self.proposed = proposed
    }
}

public struct MindJob: Codable, Sendable {
    public enum Mode: String, Codable, Sendable { case refine, summarize, ask, probe }
    public var mode: Mode
    public var transcript: Transcript
    public var model: String
    public var glossary: [String] = []
    public var question: String?
    public var notes: String?
    public var outputLanguage: String?
    /// Bir seferde okunacak belirteç; nil ise işe göre en azı.
    public var context: Int?
    public init(mode: Mode, transcript: Transcript, model: String) {
        self.mode = mode; self.transcript = transcript; self.model = model
    }
}

/// Modeli denemenin sonucu.
public struct Probe: Codable, Sendable {
    public var text: String, rate: Double          // saniyede belirteç
    public init(text: String, rate: Double) { self.text = text; self.rate = rate }
}

/// Yardımcı süreçlerin stdout satırları.
public struct Signal: Codable, Sendable {
    public var stage: String?
    public var progress: Double?
    public var text: String?         // akan yanıt parçası
    public var error: String?
    public var done: Bool?
    public init(stage: String? = nil, progress: Double? = nil, text: String? = nil, error: String? = nil, done: Bool? = nil) {
        self.stage = stage; self.progress = progress; self.text = text; self.error = error; self.done = done
    }
    public func emit() {
        guard var d = try? JSONEncoder().encode(self) else { return }
        d.append(10)
        try? FileHandle.standardOutput.write(contentsOf: d)
    }
}
