import AVFoundation
import Foundation
import Kit
import Observation

struct Note: Codable, Hashable, Identifiable { var id = UUID(); var at: Double; var text: String }

/// Tek kayıt. Her kaydın kendi klasörü vardır; ortak bir dizin dosyası yoktur,
/// dolayısıyla bozulduğunda bütün arşivi götürecek bir dosya da yoktur.
struct Record: Codable, Hashable, Identifiable {
    enum Stage: String, Codable { case recorded, transcribed, done, failed }
    var id = UUID()
    var title = ""
    var named = false                 // kullanıcı ad verdiyse özet üzerine yazmaz
    var date = Date()
    var duration: Double = 0
    var stage: Stage = .recorded
    var problem: String?
    var notes: [Note] = []
    var room = false
    var people: Int?
    var imported = false
    var project: String?
    /// Adı yoksa günü.
    var name: String { title.isEmpty ? date.formatted(Date.FormatStyle(locale: Lang.locale).day().month(.wide)) : title }
}

@MainActor @Observable
final class Store {
    static let shared = Store()
    let root: URL
    private(set) var records: [Record] = []
    private(set) var damaged = 0
    // Çizim sırasında dolarlar; gözlenselerdi her dolum yeni bir çizim başlatırdı. Olmayan dosya da (nil) hatırlanır.
    @ObservationIgnored private var transcripts: [UUID: Transcript?] = [:]
    @ObservationIgnored private var summaries: [UUID: Summary?] = [:]
    @ObservationIgnored private var profiles: [UUID: Profile?] = [:]
    /// Disk okumasından sonra görünümler tazelensin diye.
    private(set) var version = 0

    init() {
        let base = ProcessInfo.processInfo.environment["SHITSUJI_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Shitsuji2")
        root = base
        try? FileManager.default.createDirectory(at: base.appending(path: "recordings"), withIntermediateDirectories: true)
        load()
    }

    func dir(_ id: UUID) -> URL { root.appending(path: "recordings/\(id.uuidString)") }
    func file(_ id: UUID, _ name: String) -> URL { dir(id).appending(path: name) }
    func has(_ id: UUID, _ name: String) -> Bool { FileManager.default.fileExists(atPath: file(id, name).path) }
    var models: URL { root.appending(path: "models") }

    nonisolated static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e }()
    nonisolated static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    func load() {
        let base = root.appending(path: "recordings")
        var out: [Record] = []; damaged = 0
        for d in (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? [] where d.hasDirectoryPath {
            guard let data = try? Data(contentsOf: d.appending(path: "record.json")) else { continue }
            // Okunamayan kayıt atlanır ama dosyasına asla dokunulmaz.
            if let r = try? Self.decoder.decode(Record.self, from: data) { out.append(r) } else { damaged += 1 }
        }
        records = out.sorted { $0.date > $1.date }
    }

    func write<T: Encodable>(_ v: T, _ id: UUID, _ name: String) throws {
        try FileManager.default.createDirectory(at: dir(id), withIntermediateDirectories: true)
        try Self.encoder.encode(v).write(to: file(id, name), options: .atomic)
    }

    func save(_ r: Record) {
        try? write(r, r.id, "record.json")
        if let i = records.firstIndex(where: { $0.id == r.id }) { records[i] = r } else { records.append(r) }
        records.sort { $0.date > $1.date }
    }
    func update(_ id: UUID, _ f: (inout Record) -> Void) {
        guard var r = records.first(where: { $0.id == id }) else { return }
        f(&r); save(r)
    }
    func record(_ id: UUID) -> Record? { records.first { $0.id == id } }

    /// Çöp Kutusu'na taşır; Finder'dan geri alınabilir.
    func delete(_ id: UUID) {
        do { try FileManager.default.trashItem(at: dir(id), resultingItemURL: nil) } catch { return }
        records.removeAll { $0.id == id }; transcripts.removeValue(forKey: id); summaries.removeValue(forKey: id); profiles.removeValue(forKey: id)
    }

    private func read<T: Decodable>(_: T.Type, _ id: UUID, _ name: String) -> T? {
        guard let d = try? Data(contentsOf: file(id, name)) else { return nil }
        return try? Self.decoder.decode(T.self, from: d)
    }
    func transcript(_ id: UUID) -> Transcript? {
        _ = version
        if let t = transcripts[id] { return t }
        let t = read(Transcript.self, id, "transcript.json"); transcripts.updateValue(t, forKey: id); return t
    }
    func summary(_ id: UUID) -> Summary? {
        _ = version
        if let s = summaries[id] { return s }
        let s = read(Summary.self, id, "summary.json"); summaries.updateValue(s, forKey: id); return s
    }
    func profile(_ id: UUID) -> Profile? {
        _ = version
        if let p = profiles[id] { return p }
        let p = read(Profile.self, id, "profile.json"); profiles.updateValue(p, forKey: id); return p
    }
    func set(_ t: Transcript, _ id: UUID) { try? write(t, id, "transcript.json"); transcripts[id] = t; version += 1 }
    func set(_ s: Summary?, _ id: UUID) {
        if let s { try? write(s, id, "summary.json") } else { try? FileManager.default.removeItem(at: file(id, "summary.json")) }
        summaries.updateValue(s, forKey: id); version += 1
    }
    func set(_ p: Profile, _ id: UUID) { try? write(p, id, "profile.json"); profiles[id] = p; version += 1 }
    func forget(_ id: UUID) { transcripts.removeValue(forKey: id); summaries.removeValue(forKey: id); profiles.removeValue(forKey: id); version += 1 }

    // MARK: ses izleri — "bu sesi daha önce Deniz diye adlandırmıştın"

    var voices: [Person] {
        get { (try? Self.decoder.decode([Person].self, from: Data(contentsOf: root.appending(path: "voices.json")))) ?? [] }
        set { try? Self.encoder.encode(newValue).write(to: root.appending(path: "voices.json"), options: .atomic) }
    }
    func remember(_ name: String, _ voice: [Float]?) {
        guard let voice else { return }
        var v = voices
        if let i = v.firstIndex(where: { $0.name == name }), let old = v[i].voice, old.count == voice.count {
            v[i].voice = zip(old, voice).map { $0 * 0.7 + $1 * 0.3 }
        } else { v.append(Person(id: UUID().uuidString, name: name, voice: voice)) }
        voices = v
    }
}

// MARK: arama

/// Bütün kayıtların sözlerinde arka planda arar. Her kaydın yalnızca düz metnini tutar; dosya değiştiyse yeniden okur.
actor Scout {
    static let shared = Scout()
    struct Hit: Identifiable, Sendable { var id: Int; var start: Double; var end: Double; var text: String }
    private var pages: [UUID: (stamp: Date, lines: [Hit])] = [:]

    func find(_ q: String, in files: [(id: UUID, url: URL)]) -> [UUID: [Hit]] {
        var out: [UUID: [Hit]] = [:]
        for f in files {
            if Task.isCancelled { return [:] }
            let h = autoreleasepool { lines(f.id, f.url).filter { $0.text.localizedStandardContains(q) } }
            if !h.isEmpty { out[f.id] = h }
        }
        return out
    }
    private func lines(_ id: UUID, _ u: URL) -> [Hit] {
        guard let stamp = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date else { pages[id] = nil; return [] }
        if let p = pages[id], p.stamp == stamp { return p.lines }
        let t = (try? Data(contentsOf: u)).flatMap { try? Store.decoder.decode(Transcript.self, from: $0) }
        let l = (t?.utterances ?? []).map { Hit(id: $0.id, start: $0.start, end: $0.end, text: $0.text) }
        pages[id] = (stamp, l); return l
    }
}

// MARK: ayarlar

enum Place: String, CaseIterable, Identifiable { case mac, cloud, off; var id: String { rawValue } }
/// Kayıt bitince ne kadarı kendiliğinden yapılsın?
enum Depth: String, CaseIterable { case keep, listen, all }
enum Look: String, CaseIterable { case system, light, dark }

@MainActor @Observable
final class Prefs {
    static let shared = Prefs()
    private let d = UserDefaults.standard
    /// Arayüz dili: "en" ya da "tr". Konuşmanın dilinden bağımsızdır.
    var tongue: String {
        didSet {
            d.set(tongue, forKey: "tongue"); Lang.turkish = tongue == "tr"
            d.set([tongue], forKey: "AppleLanguages")       // sistemin yazdığı menüler ve izin pencereleri; sonraki açılışta
            if MindHost.shared.state == .idle { MindHost.shared.stop() }
        }
    }
    var myName: String { didSet { d.set(myName, forKey: "myName") } }
    var language: String { didSet { d.set(language, forKey: "language") } }
    var summaryLanguage: String { didSet { d.set(summaryLanguage, forKey: "summaryLanguage") } }
    var ears: Place { didSet { d.set(ears.rawValue, forKey: "ears") } }
    var mind: Place { didSet { d.set(mind.rawValue, forKey: "mind") } }
    var earModel: String { didSet { d.set(earModel, forKey: "earModel") } }
    var mindModel: String { didSet { d.set(mindModel, forKey: "mindModel") } }
    /// Dil modeli işten sonra bellekte kaç dakika kalsın; -1 hep.
    var linger: Int { didSet { d.set(linger, forKey: "linger") } }
    /// Özette bir seferde okunan belirteç; 0 kendiliğinden.
    var reach: Int { didSet { d.set(reach, forKey: "reach") } }
    var mend: Bool { didSet { d.set(mend, forKey: "mend") } }
    var recognize: Bool { didSet { d.set(recognize, forKey: "recognize") } }
    var after: Depth { didSet { d.set(after.rawValue, forKey: "after") } }
    var look: Look { didSet { d.set(look.rawValue, forKey: "look") } }
    var menuBar: Bool { didSet { d.set(menuBar, forKey: "menuBar") } }
    /// Rafta aylara göre mi, projelere göre mi?
    var byProject: Bool { didSet { d.set(byProject, forKey: "byProject") } }
    var cloudURL: String { didSet { d.set(cloudURL, forKey: "cloudURL") } }
    var cloudModel: String { didSet { d.set(cloudModel, forKey: "cloudModel") } }
    var glossary: [String] { didSet { d.set(glossary, forKey: "glossary") } }

    init() {
        let l = d.string(forKey: "tongue") ?? "en"
        tongue = l; Lang.turkish = l == "tr"
        d.set([l], forKey: "AppleLanguages")
        myName = d.string(forKey: "myName") ?? NSFullUserName().split { " _.".contains($0) }.first.map { $0.prefix(1) + $0.dropFirst().lowercased() } ?? L("Ben", "Me")
        language = d.string(forKey: "language") ?? "auto"
        summaryLanguage = d.string(forKey: "summaryLanguage") ?? "same"
        ears = Place(rawValue: d.string(forKey: "ears") ?? "") ?? .mac
        mind = Place(rawValue: d.string(forKey: "mind") ?? "") ?? .mac
        earModel = d.string(forKey: "earModel") ?? (d.bool(forKey: "careful") ? "ggml-large-v3-q5_0.bin" : "ggml-large-v3-turbo-q8_0.bin")
        mindModel = d.string(forKey: "mindModel") ?? "Qwen3.5-9B-Q4_K_M.gguf"
        linger = d.object(forKey: "linger") as? Int ?? 5
        reach = d.integer(forKey: "reach")
        mend = d.object(forKey: "mend") as? Bool ?? true
        recognize = d.object(forKey: "recognize") as? Bool ?? true
        after = Depth(rawValue: d.string(forKey: "after") ?? "") ?? .all
        look = Look(rawValue: d.string(forKey: "look") ?? "") ?? .system
        menuBar = d.object(forKey: "menuBar") as? Bool ?? true
        byProject = d.bool(forKey: "byProject")
        cloudURL = d.string(forKey: "cloudURL") ?? "https://api.openai.com/v1"
        cloudModel = d.string(forKey: "cloudModel") ?? ""
        glossary = d.stringArray(forKey: "glossary") ?? []
    }
    func learn(_ w: String) {
        let w = w.trimmingCharacters(in: .whitespacesAndNewlines)
        guard w.count > 1, !glossary.contains(where: { $0.caseInsensitiveCompare(w) == .orderedSame }) else { return }
        glossary.append(w)
    }
}

/// Anahtarlar yalnızca Anahtar Zinciri'nde durur.
enum Keys {
    enum Name: String { case assembly = "assemblyai", cloud = "cloud" }
    private static func q(_ n: Name) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.shitsuji.mac", kSecAttrAccount as String: n.rawValue]
    }
    static func get(_ n: Name) -> String? {
        var a = q(n); a[kSecReturnData as String] = true
        var r: CFTypeRef?
        guard SecItemCopyMatching(a as CFDictionary, &r) == errSecSuccess, let d = r as? Data, !d.isEmpty else { return nil }
        return String(decoding: d, as: UTF8.self)
    }
    static func set(_ n: Name, _ v: String) {
        SecItemDelete(q(n) as CFDictionary)
        let v = v.trimmingCharacters(in: .whitespacesAndNewlines); guard !v.isEmpty else { return }
        var a = q(n); a[kSecValueData as String] = Data(v.utf8)
        SecItemAdd(a as CFDictionary, nil)
    }
}
