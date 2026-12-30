import SwiftUI
import UniformTypeIdentifiers
import Kit

struct SettingsView: View {
    @Environment(Prefs.self) private var prefs
    @State private var tab = Shot.tab
    var body: some View {
        TabView(selection: $tab) {
            Tab(L("Genel", "General"), systemImage: "gearshape", value: 0) { General() }
            Tab(L("Sözlük ve sesler", "Words and voices"), systemImage: "character.book.closed", value: 1) { Known() }
            Tab(L("Motorlar", "Engines"), systemImage: "waveform", value: 2) { Engines { tab = 3 } }
            Tab(L("Modeller", "Models"), systemImage: "shippingbox", value: 3) { Models() }
        }
        .id(prefs.tongue).frame(width: 660, height: 620)
    }
}

private struct Small: View { var t: String; var body: some View { Text(t).font(.callout).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true) } }

private struct General: View {
    @Environment(Prefs.self) private var p
    @Environment(Store.self) private var store
    @State private var sound: Int64?
    nonisolated private static func weigh(_ u: URL) -> Int64 {
        let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]); var n: Int64 = 0
        while let f = e?.nextObject() as? URL { n += Int64((try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0) }
        return n
    }
    var body: some View {
        @Bindable var p = p
        Form {
            Section {
                TextField(L("Transkriptte adın", "Your name in transcripts"), text: $p.myName)
                Picker(L("Görünüm", "Appearance"), selection: $p.look) { Text(L("Sistemle aynı", "Same as system")).tag(Look.system); Text(L("Açık", "Light")).tag(Look.light); Text(L("Koyu", "Dark")).tag(Look.dark) }
                Toggle(L("Menü çubuğunda göster", "Show in menu bar"), isOn: $p.menuBar)
            }
            Section(L("Dil", "Language")) {
                Picker(L("Uygulama", "App"), selection: $p.tongue) { Text(verbatim: "English").tag("en"); Text(verbatim: "Türkçe").tag("tr") }
                Picker(L("Konuşma", "Speech"), selection: $p.language) { Text(L("Kendin anla", "Detect")).tag("auto"); Text(L("Türkçe", "Turkish")).tag("tr"); Text(L("İngilizce", "English")).tag("en") }
                Picker(L("Özet", "Summary"), selection: $p.summaryLanguage) { Text(L("Konuşmanın dili", "Same as the conversation")).tag("same"); Text(L("Türkçe", "Turkish")).tag("tr"); Text(L("İngilizce", "English")).tag("en") }
            }
            Section(L("Kayıt bitince", "When a recording ends")) {
                Picker(L("Kendiliğinden", "Automatically"), selection: $p.after) { Text(L("Yazıya dök ve özetle", "Transcribe and summarise")).tag(Depth.all); Text(L("Yalnızca yazıya dök", "Only transcribe")).tag(Depth.listen); Text(L("Hiçbir şey yapma", "Do nothing")).tag(Depth.keep) }
                if p.after != .all { Small(t: L("Kalanını istediğin zaman kaydın sayfasından başlatırsın.", "You can start the rest any time from the recording's page.")) }
            }
            Section(L("Depolama", "Storage")) {
                LabeledContent(L("Kayıtlar", "Recordings")) { HStack { Text(sound.map(\.gb) ?? "…").monospacedDigit(); Button(L("Finder'da göster", "Show in Finder")) { NSWorkspace.shared.open(store.root.appending(path: "recordings")) } } }
                LabeledContent(L("Modeller", "Models")) { Text(ModelRoom.shared.used.gb).monospacedDigit() }
                if store.damaged > 0 { Text(L("\(store.damaged) kayıt okunamadı; dosyaları yerinde duruyor.", "Recordings that couldn't be read: \(store.damaged). Their files are untouched.")).foregroundStyle(Tone.red) }
            }
        }.formStyle(.grouped)
        .task {
            let u = store.root.appending(path: "recordings")
            sound = await Task.detached { Self.weigh(u) }.value
        }
    }
}

private struct Known: View {
    @Environment(Prefs.self) private var p
    @Environment(Store.self) private var store
    @State private var new = ""
    @State private var voices: [Person] = []
    var body: some View {
        @Bindable var p = p
        Form {
            Section(L("Sözlük", "Words")) {
                HStack {
                    TextField(L("Yeni terim", "New term"), text: $new, prompt: Text(L("Ad ya da terim; virgülle birden çok", "Name or term; separate several with commas"))).labelsHidden().onSubmit(add)
                    Button(L("Ekle", "Add"), action: add).disabled(new.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Small(t: L("Dinlerken ipucu olur. Transkriptte bir kelimeyi düzeltince kendiliğinden eklenir.", "Used as hints while transcribing. Words you correct in a transcript are added automatically."))
                ForEach(p.glossary.sorted { $0.localizedCompare($1) == .orderedAscending }, id: \.self) { w in line(w) { p.glossary.removeAll { $0 == w } } }
            }
            Section(L("Tanınan sesler", "Known voices")) {
                Toggle(L("Adlandırdığın kişileri sonraki kayıtlarda sesinden tanı", "Recognise people you've named by their voice"), isOn: $p.recognize)
                ForEach(voices) { v in line(v.name) { store.voices.removeAll { $0.id == v.id }; voices = store.voices } }
                if voices.isEmpty { Small(t: L("Henüz kimse yok. Kayıtta bir konuşmacıya ad verince sesi burada görünür.", "Nobody yet. Name a speaker in a recording and their voice shows up here.")) }
            }
        }.formStyle(.grouped).onAppear { voices = store.voices }
    }
    private func line(_ s: String, _ del: @escaping () -> Void) -> some View {
        HStack { Text(s); Spacer(); Button(action: del) { Image(systemName: "minus.circle") }.buttonStyle(.plain).foregroundStyle(Tone.soft).accessibilityLabel(L("\(s) sil", "Remove \(s)")) }
    }
    private func add() { for w in new.split(separator: ",") { p.learn(String(w)) }; new = "" }
}

private struct Engines: View {
    var manage: () -> Void
    @Environment(Prefs.self) private var p
    @State private var room = ModelRoom.shared
    @State private var aai = Keys.get(.assembly) ?? ""
    @State private var cloud = Keys.get(.cloud) ?? ""
    @State private var found: [String] = []
    @State private var reply: (String, Bool)?
    @State private var trying = false

    var body: some View {
        @Bindable var p = p
        Form {
            Section(L("Dinleme", "Transcription")) {
                Picker(L("Nerede", "Where"), selection: $p.ears) { Text(L("Bu Mac", "This Mac")).tag(Place.mac); Text("AssemblyAI").tag(Place.cloud) }.pickerStyle(.segmented)
                if p.ears == .mac {
                    pick(.ears, $p.earModel)
                    Toggle(L("Şüpheli kelimeleri bağlama göre yeniden dinle", "Listen again to doubtful words using context"), isOn: $p.mend)
                } else {
                    SecureField(L("AssemblyAI anahtarı", "AssemblyAI key"), text: $aai).onChange(of: aai) { Keys.set(.assembly, aai) }
                    Small(t: L("Ses AssemblyAI sunucularına yüklenir. Bu Mac'te dinleme modeli gerekmez.", "Audio is uploaded to AssemblyAI's servers. No speech model is needed on this Mac."))
                }
            }
            Section(L("Özet ve soru", "Summaries and questions")) {
                Picker(L("Nerede", "Where"), selection: $p.mind) { Text(L("Bu Mac", "This Mac")).tag(Place.mac); Text(L("Sunucu ya da bulut", "Server or cloud")).tag(Place.cloud); Text(L("Kapalı", "Off")).tag(Place.off) }.pickerStyle(.segmented)
                switch p.mind {
                case .mac:
                    pick(.mind, $p.mindModel)
                    Picker(L("Bir seferde okuduğu", "Reads at a time"), selection: $p.reach) { Text(L("Olağan", "Normal")).tag(0); Text(L("Geniş", "Large")).tag(24_576); Text(L("Çok geniş", "Very large")).tag(49_152) }
                    if p.reach > 0 { Small(t: L("Uzun toplantıyı daha az parçaya böler. Daha çok bellek ister; büyük modellerde işe yarar, küçük model madde atlayabilir.", "Splits long meetings into fewer parts. Needs more memory; helps with large models, but a small one may miss items.")) }
                    Picker(L("İşten sonra bellekte kalsın", "Keep in memory after a job"), selection: $p.linger) { Text(L("Hemen kapat", "Close right away")).tag(0); Text(L("5 dakika", "5 minutes")).tag(5); Text(L("30 dakika", "30 minutes")).tag(30); Text(L("Hep açık", "Always on")).tag(-1) }
                case .cloud: server(p)
                case .off: Small(t: L("Kayıtlar yalnızca yazıya dökülür. Dil modeli çalışmaz ve gerekmez.", "Recordings are only transcribed. No language model runs or is needed."))
                }
            }
        }.formStyle(.grouped)
    }

    @ViewBuilder private func pick(_ k: Engine.Kind, _ id: Binding<String>) -> some View {
        let ready = room.ready(k)
        LabeledContent("Model") {
            HStack {
                if ready.isEmpty { Text(L("Kurulu model yok", "No model installed")).foregroundStyle(Tone.red) }
                else { Picker("Model", selection: Binding(get: { room.current(k)?.id ?? "" }, set: { id.wrappedValue = $0 })) { ForEach(ready) { Text($0.name).tag($0.id) } }.labelsHidden().fixedSize() }
                Button(ready.isEmpty ? L("Model indir", "Download a model") : L("Modeller…", "Models…"), action: manage)
            }
        }
    }

    @ViewBuilder private func server(_ p: Prefs) -> some View {
        @Bindable var p = p
        LabeledContent(L("Adres (OpenAI uyumlu)", "Address (OpenAI compatible)")) {
            HStack {
                TextField(L("Adres", "Address"), text: $p.cloudURL).labelsHidden()
                Menu(L("Hazır", "Presets")) {
                    ForEach([(L("Ollama, bu Mac", "Ollama, this Mac"), "http://localhost:11434/v1"), (L("LM Studio, bu Mac", "LM Studio, this Mac"), "http://localhost:1234/v1"), ("OpenAI", "https://api.openai.com/v1"), ("OpenRouter", "https://openrouter.ai/api/v1")], id: \.1) { x in
                        Button(x.0) { p.cloudURL = x.1; p.cloudModel = ""; found = []; reply = nil }
                    }
                }.fixedSize()
            }
        }
        SecureField(L("Anahtar (gerekiyorsa)", "Key (if needed)"), text: $cloud).onChange(of: cloud) { Keys.set(.cloud, cloud) }
        LabeledContent("Model") {
            HStack {
                TextField("Model", text: $p.cloudModel).labelsHidden()
                if !found.isEmpty { Menu(L("Seç", "Choose")) { ForEach(found, id: \.self) { m in Button(m) { p.cloudModel = m } } }.fixedSize() }
            }
        }
        HStack {
            Button(trying ? L("Bağlanıyor…", "Connecting…") : L("Bağlantıyı dene", "Test connection"), action: test).disabled(trying)
            if let reply { Text(reply.0).font(.callout).foregroundStyle(reply.1 ? Tone.soft : Tone.red).lineLimit(3) }
        }
        let own = ["localhost", "127.0.0.1", "[::1]"].contains { p.cloudURL.contains($0) }
        if p.cloudURL.hasPrefix("http://"), !own { Text(L("Bu adres şifresiz: transkript ağda açık metin olarak gider.", "This address isn't encrypted: the transcript travels over the network as plain text.")).font(.callout).foregroundStyle(Tone.red) }
        else { Small(t: own ? L("Transkript bu Mac'ten çıkmaz.", "The transcript stays on this Mac.") : L("Transkript bu adrese gönderilir.", "The transcript is sent to this address.")) }
    }
    private func test() {
        trying = true; reply = nil
        Task {
            do {
                found = try await CloudBrain.models()
                if p.cloudModel.isEmpty { reply = (L("Bağlandı. \(found.count) model var; birini seç.", "Connected. Pick one of the \(found.count) models."), true) }
                else if let b = CloudBrain.configured() {
                    let a = try await b.complete(system: "Answer with one word.", user: "Say: tamam", grammar: nil, limit: 20, onText: nil)
                    reply = (a.isEmpty ? L("Boş yanıt geldi.", "Got an empty answer.") : L("Çalışıyor.", "It works."), !a.isEmpty)
                }
            } catch { reply = (error.localizedDescription, false) }
            trying = false
        }
    }
}

// MARK: modeller

private struct Models: View {
    @State private var room = ModelRoom.shared
    @State private var host = MindHost.shared
    @State private var link = ""
    @State private var repo = ""
    @State private var variants: [Hub.Variant] = []
    @State private var problem: String?
    @State private var looking = false
    @State private var clear = false

    var body: some View {
        Form {
            Section { Running() }
            Section(L("Dil modelleri", "Language models")) { ForEach(room.all(.mind)) { EngineRow(e: $0) } }
            Section(L("Dinleme modelleri", "Speech models")) { ForEach(room.all(.ears)) { EngineRow(e: $0) } }
            Section(L("Başka model ekle", "Add another model")) {
                HStack {
                    TextField("Hugging Face", text: $link, prompt: Text(L("Hugging Face bağlantısı ya da sahip/depo", "Hugging Face link or owner/repo"))).labelsHidden().onSubmit(look)
                    Button(looking ? L("Bakılıyor…", "Looking…") : L("Bul", "Find"), action: look).disabled(looking || link.isEmpty)
                }
                if let problem { Text(problem).font(.callout).foregroundStyle(Tone.red) }
                ForEach(variants) { v in
                    HStack {
                        Text(v.name).lineLimit(1).truncationMode(.middle); Spacer()
                        if !Hub.fits(v.bytes, memory: ModelRoom.memory) { Text(L("Belleğe sığmaz", "Won't fit in memory")).font(.callout).foregroundStyle(Tone.red) }
                        Text(v.bytes.gb).monospacedDigit().foregroundStyle(Tone.soft)
                        Button(L("İndir", "Download")) { room.add(v, from: repo); variants = []; link = "" }
                    }
                }
                HStack {
                    Button(L("GGUF dosyası seç…", "Choose GGUF file…")) { choose(.mind) }
                    Button(L("Whisper dosyası seç…", "Choose Whisper file…")) { choose(.ears) }
                }
                Small(t: L("Seçtiğin dosya olduğu yerden okunur; kopyalanmaz.", "The file is read from where it is, not copied."))
            }
            Section {
                LabeledContent(L("Modellerin kapladığı yer", "Space used by models")) { HStack { Text(room.used.gb).monospacedDigit(); Button(L("Hepsini kaldır…", "Remove all…")) { clear = true }.disabled(room.used == 0) } }
            }
        }
        .formStyle(.grouped)
        .onAppear { room.refresh() }
        .confirmationDialog(L("İndirilen bütün modeller silinsin mi?", "Delete all downloaded models?"), isPresented: $clear) {
            Button(L("\(room.used.gb) yer aç", "Free up \(room.used.gb)"), role: .destructive) { for e in room.all(.mind) + room.all(.ears) where e.local == nil && room.here.contains(e.id) { room.remove(e) } }
        } message: { Text(L("Kayıtların etkilenmez. İstediğin zaman buradan yeniden indirirsin; o zamana dek bu Mac'te dinleme ve özet çalışmaz.", "Your recordings aren't affected. You can download them again here any time; until then this Mac can't transcribe or summarise.")) }
    }
    private func look() {
        problem = nil; variants = []
        guard let x = Hub.parse(link) else { problem = L("Bu bir Hugging Face adresi gibi görünmüyor.", "That doesn't look like a Hugging Face address."); return }
        looking = true; repo = x.repo
        Task {
            do { let v = try await room.look(x.repo); variants = x.file.map { f in v.filter { $0.files.contains(f) } }.flatMap { $0.isEmpty ? nil : $0 } ?? v } catch { problem = error.localizedDescription }
            looking = false
        }
    }
    private func choose(_ k: Engine.Kind) {
        let p = NSOpenPanel(); p.allowedContentTypes = [UTType(filenameExtension: k == .mind ? "gguf" : "bin") ?? .data]; p.prompt = L("Ekle", "Add")
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try room.add(file: u, k); problem = nil } catch { problem = error.localizedDescription }
    }
}

/// Dil modeli şu an bellekte mi?
private struct Running: View {
    @Environment(Prefs.self) private var p
    @Environment(Pipeline.self) private var pipe
    @State private var room = ModelRoom.shared
    @State private var host = MindHost.shared
    @State private var said: String?

    var body: some View {
        let e = room.current(.mind)
        HStack(spacing: 12) {
            Circle().fill(host.state == .off ? Tone.line : host.state == .idle ? Color(Dye.others[2].main) : Tone.red).frame(width: 11, height: 11)
            VStack(alignment: .leading, spacing: 2) {
                Text(e == nil ? L("Dil modeli kurulu değil", "No language model installed") : label).fontWeight(.semibold)
                Text(said ?? detail(e)).font(.callout).foregroundStyle(Tone.soft).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if host.state == .off { Button(L("Başlat", "Start")) { start(e!) }.disabled(e == nil) }
            else { Button(L("Durdur", "Stop")) { said = nil; host.stop() } }
        }
        .task(id: host.state) { while !Task.isCancelled, host.state != .off { host.measure(); try? await Task.sleep(for: .seconds(2)) } }
    }
    private var label: String { switch host.state { case .off: L("Dil modeli kapalı", "Language model is off"); case .waking: L("Belleğe yükleniyor", "Loading into memory"); case .busy: L("Çalışıyor", "Working"); case .idle: L("Açık, iş bekliyor", "On, waiting for work") } }
    private func detail(_ e: Engine?) -> String {
        guard let e else { return L("Aşağıdan bir model indir ya da Motorlar'da başka bir yol seç.", "Download a model below or pick another option in Engines.") }
        if host.state == .off { return p.mind == .mac ? L("\(e.name) ilk işte kendiliğinden açılır.", "\(e.name) starts on its own when there is work.") : L("Motorlar'da bu Mac seçili değil; model kullanılmıyor.", "This Mac isn't selected in Engines, so the model isn't used.") }
        return (room.all(.mind).first { room.path($0) == host.model }?.name ?? e.name) + (host.memory > 0 ? L(", \(host.memory.gb) bellek", ", \(host.memory.gb) memory") : "")
    }
    private func start(_ e: Engine) {
        said = nil
        Task { do { _ = try await host.probe(room.path(e)) } catch is CancellationError {} catch { said = error.localizedDescription } }
    }
}

private struct EngineRow: View {
    var e: Engine
    @Environment(Prefs.self) private var p
    @State private var room = ModelRoom.shared
    @State private var host = MindHost.shared
    @State private var result: String?
    @State private var testing = false
    @State private var sure = false

    var body: some View {
        let here = room.here.contains(e.id), load = room.loads[e.id], fits = e.kind == .ears || Hub.fits(e.bytes, memory: ModelRoom.memory)
        let chosen = here && room.current(e.kind)?.id == e.id
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button { if e.kind == .ears { p.earModel = e.id } else { p.mindModel = e.id } } label: {
                    Image(systemName: chosen ? "largecircle.fill.circle" : "circle").foregroundStyle(chosen ? Tone.red : Tone.soft)
                }.buttonStyle(.plain).disabled(!here).opacity(here ? 1 : 0).accessibilityLabel(chosen ? L("\(e.name) seçili", "\(e.name) is selected") : L("\(e.name) modelini kullan", "Use \(e.name)")).help(L("Bunu kullan", "Use this one"))
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.name).lineLimit(1).truncationMode(.middle)
                    Text(result ?? e.note).font(.callout).foregroundStyle(Tone.soft).lineLimit(3)
                }
                Spacer()
                if !fits { Text(L("Belleğe sığmaz", "Won't fit in memory")).font(.callout).foregroundStyle(Tone.red).help(L("Bu Mac'in belleği \((Int64(ModelRoom.memory) / 1_073_741_824)) GB", "This Mac has \((Int64(ModelRoom.memory) / 1_073_741_824)) GB of memory")) }
                Text(e.bytes > 0 ? e.bytes.gb : "").monospacedDigit().foregroundStyle(Tone.soft)
                if here {
                    if e.kind == .mind { Button(testing ? L("Deneniyor…", "Trying…") : L("Dene", "Try"), action: test).disabled(testing || host.state == .busy || host.state == .waking) }
                    Button(L("Kaldır", "Remove")) { sure = true }
                } else if let load, load.running { Button(L("Duraklat", "Pause")) { room.pause(e) } }
                else if load?.done ?? 0 > 0 { Button(L("Sürdür", "Resume")) { room.download(e) }; Button(L("Sil", "Delete")) { room.remove(e) } }
                else if e.local != nil { Button(L("Listeden çıkar", "Remove from list")) { room.forget(e) } }
                else { Button(L("İndir", "Download")) { room.download(e) } }
            }
            if let load, !here {
                ProgressView(value: Double(load.done), total: Double(max(load.total, load.done, 1))).tint(Tone.red)
                Text(load.failure ?? "\(load.done.gb) / \(load.total.gb)" + (load.running && load.speed > 0 ? L(", saniyede \(Int64(load.speed).gb)", ", \(Int64(load.speed).gb) per second") + left(load) : load.running ? "" : L(", duraklatıldı", ", paused")))
                    .font(.callout).monospacedDigit().foregroundStyle(load.failure == nil ? Tone.soft : Tone.red)
            }
        }
        .contextMenu { if room.isOwn(e) { Button(L("Listeden çıkar", "Remove from list")) { room.forget(e) } } }
        .confirmationDialog(e.local == nil ? L("\(e.name) silinsin mi?", "Delete \(e.name)?") : L("\(e.name) listeden çıkarılsın mı?", "Remove \(e.name) from the list?"), isPresented: $sure) {
            Button(e.local == nil ? L("Sil ve \(e.bytes.gb) yer aç", "Delete and free up \(e.bytes.gb)") : L("Listeden çıkar", "Remove from list"), role: .destructive) { result = nil; if e.local == nil { room.remove(e) } else { room.forget(e) } }
        } message: { Text(e.local == nil ? L("Burada kalır; istediğinde tek tuşla yeniden indirirsin.", "It stays listed here, so you can download it again with one click.") : L("Dosyana dokunulmaz.", "Your file isn't touched.")) }
    }
    private func left(_ l: ModelRoom.Load) -> String {
        let s = Double(l.total - l.done) / max(1, l.speed); return s > 5 ? ", " + span(s) + L(" kaldı", " left") : ""
    }
    private func test() {
        testing = true; result = nil
        Task {
            do { let r = try await host.probe(room.path(e)); result = L("Saniyede \(Int(r.rate.rounded())) belirteç. “\(r.text)”", "\(Int(r.rate.rounded())) tokens per second. “\(r.text)”") } catch is CancellationError {} catch { result = error.localizedDescription }
            testing = false
        }
    }
}
