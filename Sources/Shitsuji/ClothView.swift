import SwiftUI
import Kit

/// Bir kayıt: üstte kilim, altında öz ve sözler. Üçü birbirine bağlıdır.
struct ClothView: View {
    let id: UUID
    var back: () -> Void
    @Environment(Store.self) private var store
    @Environment(Pipeline.self) private var pipe
    @State private var player = Player()
    @State private var lit: [Int] = Shot.lit           // özette üzerine gelinen maddenin sözleri
    @State private var jump: Int?
    @State private var title = ""

    var body: some View {
        if let r = store.record(id) {
            let t = store.transcript(id)
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Button(action: back) { Image(systemName: "arrow.left").font(.system(size: 17, weight: .semibold)).frame(width: 34, height: 34).contentShape(Rectangle()) }
                            .buttonStyle(.plain).keyboardShortcut(.cancelAction).help(L("Kayıtlara dön (esc)", "Back to recordings (esc)")).accessibilityLabel(L("Kayıtlara dön", "Back to recordings"))
                        TextField(r.name, text: $title).textFieldStyle(.plain).font(.title(36)).onSubmit(rename)
                        ProjectMenu(ids: [id], current: r.project)
                        Menu {
                            Button(L("Transkripti kopyala", "Copy transcript")) { Export.copy(Export.transcript(r, t)) }.disabled(t == nil)
                            Button(L("Özeti kopyala", "Copy summary")) { Export.copy(Export.summary(r, t, store.summary(id))) }.disabled(store.summary(id) == nil)
                            Button(L("Markdown olarak kaydet…", "Save as Markdown…")) { Export.save(r, t, store.summary(id)) }.disabled(t == nil)
                            Divider()
                            Button(L("Yeniden özetle", "Summarise again")) { store.update(id) { $0.stage = .transcribed }; pipe.enqueue(id) }.disabled(t == nil)
                            Menu(L("Baştan dinle", "Transcribe again")) {
                                Button(L("Kişi sayısını kendin bul", "Work out how many people")) { store.update(id) { $0.people = nil }; pipe.redo(id) }
                                ForEach(1..<9) { n in Button(L("Karşı tarafta \(n) kişi var", "\(n) on the other side")) { store.update(id) { $0.people = n }; pipe.redo(id) } }
                            }
                            Toggle(L("Odada birden çok kişi vardı", "Several people were in the room"), isOn: Binding(get: { r.room }, set: { v in store.update(id) { $0.room = v } }))
                            Divider()
                            Button(L("Finder'da göster", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([store.dir(id)]) }
                            Button(L("Çöpe at", "Move to Trash"), role: .destructive) { player.stop(); pipe.cancel(id); store.delete(id); back() }
                        } label: { Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).frame(width: 34, height: 34) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("Diğer işlemler", "More actions"))
                    }
                    RecordWeave(id: id, knot: 4, lit: ranges(t), playhead: player.playing || player.time > 0 ? player.time : nil) { player.seek($0); if !player.playing { player.play() } }
                        .frame(height: 136)
                    controls(r)
                }
                .padding(.horizontal, 44).padding(.top, 10).padding(.bottom, 14)
                if let w = pipe.current, w.id == id, t == nil { Waiting(label: w.label, p: w.progress) }
                else if let t { columns(r, t) }
                else { Idle(r: r) }
            }
            .frame(maxWidth: 1320).frame(maxWidth: .infinity)
            .onAppear { title = r.title; player.load(id) }
            .onDisappear { rename(); player.stop() }
            .onChange(of: r.title) { title = r.title }
            .onChange(of: r.stage) { if !player.playing { player.load(id) } }
            .background { Button("") { player.toggle() }.keyboardShortcut("p").opacity(0) }
        }
    }

    private func rename() {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard let r = store.record(id), t != r.title, !t.isEmpty else { return }
        store.update(id) { $0.title = t; $0.named = true }
    }
    private func ranges(_ t: Transcript?) -> [ClosedRange<Double>]? {
        guard let t, !lit.isEmpty else { return nil }
        let s = Set(lit), pad = min(2, (t.utterances.last?.end ?? 0) / 400)      // uzun kayıtta kısa söz de görünsün, kısa kayıtta komşusuna taşmasın
        return t.utterances.filter { s.contains($0.id) }.map { ($0.start - pad)...(max($0.end, $0.start) + pad) }
    }

    private func controls(_ r: Record) -> some View {
        HStack(spacing: 14) {
            Button { player.toggle() } label: { Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.system(size: 14)).frame(width: 36, height: 30).background(Tone.card, in: .rect(cornerRadius: 8)) }
                .buttonStyle(.plain).disabled(!player.ready).help(L("Çal / duraklat (⌘P)", "Play / pause (⌘P)")).accessibilityLabel(player.playing ? L("Duraklat", "Pause") : L("Çal", "Play"))
            Text("\(clock(player.time)) / \(clock(r.duration))").font(.label(14)).monospacedDigit().foregroundStyle(Tone.soft)
            Menu("\(player.rate.formatted())×") { ForEach([1, 1.25, 1.5, 1.75, 2] as [Float], id: \.self) { x in Button("\(x.formatted())×") { player.rate = x } } }
                .menuStyle(.borderlessButton).fixedSize().font(.label(14))
            Spacer()
            if let w = pipe.current, w.id == id {
                Text(L("\(w.label), %\(Int(w.progress * 100))", "\(w.label), \(Int(w.progress * 100))%")).font(.label(14)).monospacedDigit().foregroundStyle(Tone.soft)
                Button(L("Durdur", "Stop")) { pipe.cancel(id) }
            } else if pipe.queue.contains(id) { Text(L("Sırada", "Queued")).font(.label(14)).foregroundStyle(Tone.soft) }
            else if let p = r.problem { Text(p).font(.label(14)).foregroundStyle(Tone.red).lineLimit(2); Button(L("Yeniden dene", "Try again")) { pipe.enqueue(id) } }
            else if let t = store.transcript(id) {
                if t.unsplit == true {
                    Text(L("Sesler ayrılamadı", "Speakers couldn't be told apart")).font(.label(14)).foregroundStyle(Tone.red)
                        .help(L("Konuşmacı modeli indirilemedi ya da açılamadı. İnternete bağlanıp baştan dinlet.", "The speaker model couldn't be downloaded or opened. Connect to the internet and transcribe again."))
                    Button(L("Baştan dinle", "Transcribe again")) { pipe.redo(id) }
                }
                People(id: id, t: t)
            }
        }
    }

    private func columns(_ r: Record, _ t: Transcript) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Gist(id: id, t: t, lit: $lit) { go($0, t) }.frame(width: 430)
            Rectangle().fill(Tone.line).frame(width: 1).padding(.top, 14)
            Lines(id: id, t: t, player: player, lit: lit, jump: $jump)
        }
    }
    private func go(_ n: Int, _ t: Transcript) {
        guard let u = t.utterances.first(where: { $0.id == n }) else { return }
        jump = n; player.play(from: max(0, u.start - 0.2))
    }
}

private struct Waiting: View {
    var label: String, p: Double
    var body: some View {
        VStack(spacing: 8) {
            Text(L("%\(Int(p * 100))", "\(Int(p * 100))%")).font(.title(84)).monospacedDigit().contentTransition(.numericText())
            Text(label).font(.system(size: 17)).foregroundStyle(Tone.soft)
            Text(L("Kilim boyandıkça ilerliyor. Pencereyi kapatabilirsin.", "The kilim fills in as it goes. You can close the window.")).font(.label()).foregroundStyle(Tone.soft)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
private struct Idle: View {
    var r: Record
    @Environment(Pipeline.self) private var pipe
    var body: some View {
        VStack(spacing: 16) {
            Text(pipe.queue.contains(r.id) ? L("Sırasını bekliyor", "Waiting its turn") : L("Ses burada, sözleri henüz çıkarılmadı", "The audio is here, but not transcribed yet")).font(.title(30))
            if !pipe.busy(r.id) { Button(L("Dinle ve özetle", "Transcribe and summarise")) { pipe.enqueue(r.id) }.controlSize(.large).buttonStyle(.borderedProminent).tint(Tone.red) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: kişiler

private struct People: View {
    let id: UUID, t: Transcript
    @State private var open: String?
    var body: some View {
        HStack(spacing: 6) {
            ForEach(t.speakers) { p in
                Button { open = p.id } label: {
                    HStack(spacing: 7) {
                        Rectangle().fill(Dye.of(p.id, in: t.speakers).fill).frame(width: 11, height: 11).rotationEffect(.degrees(45))
                        Text(p.label + (p.guessed == true ? "?" : "")).font(.label(14)).lineLimit(1)
                    }.padding(.horizontal, 9).frame(height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(p.guessed == true ? L("Sesinden tanındı; doğruysa onayla", "Recognised by voice; confirm if it's right") : L("Adlandır", "Name"))
                .popover(isPresented: Binding(get: { open == p.id }, set: { if !$0 { open = nil } })) { Naming(id: id, t: t, p: p) { open = nil } }
            }
        }
    }
}

private struct Naming: View {
    let id: UUID, t: Transcript, p: Person
    var close: () -> Void
    @Environment(Store.self) private var store
    @State private var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(L("Adı", "Name"), text: $name).textFieldStyle(.roundedBorder).frame(width: 230).onSubmit(save)
            Text(p.voice == nil ? L("Ad bu kayıttaki bütün sözlerine işlenir.", "The name is applied to everything they say in this recording.") : L("Ad bütün sözlerine işlenir. Sesi de bu Mac'te saklanır; sonraki kayıtta tanınır.", "The name is applied to everything they say. Their voice is kept on this Mac and recognised in later recordings."))
                .font(.label(12)).foregroundStyle(Tone.soft).frame(width: 230, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            HStack {
                if t.speakers.count > 1 {
                    Menu(L("Şununla aynı kişi", "Same person as")) { ForEach(t.speakers.filter { $0.id != p.id }) { o in Button(o.label) { merge(o.id) } } }.fixedSize()
                }
                Spacer(); Button(L("Kaydet", "Save"), action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).onAppear { name = p.unnamed ? "" : p.name }
    }
    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces); guard !n.isEmpty, var x = store.transcript(id), let i = x.speakers.firstIndex(where: { $0.id == p.id }) else { return close() }
        x.speakers[i].name = n; x.speakers[i].guessed = false
        store.set(x, id); store.remember(n, p.voice); Prefs.shared.learn(n); close()
    }
    private func merge(_ into: String) {
        guard var x = store.transcript(id) else { return }
        for i in x.utterances.indices where x.utterances[i].speaker == p.id { x.utterances[i].speaker = into }
        x.speakers.removeAll { $0.id == p.id }; store.set(x, id); close()
    }
}

// MARK: öz

private struct Gist: View {
    let id: UUID, t: Transcript
    @Binding var lit: [Int]
    var go: (Int) -> Void
    @Environment(Store.self) private var store
    @Environment(Pipeline.self) private var pipe

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if let s = store.summary(id) {
                    Text(s.gist).font(.system(size: 18)).lineSpacing(5).textSelection(.enabled)
                    list(L("Yapılacaklar", "To do"), s.actions, check: true)
                    list(L("Kararlar", "Decisions"), s.decisions)
                    list(L("Açık kalanlar", "Open questions"), s.questions)
                    if !s.chapters.isEmpty {
                        section(L("Akış", "How it went")) {
                            ForEach(s.chapters) { c in
                                Row(ids: reach(c, s), lit: $lit, go: { go(c.from) }) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(alignment: .firstTextBaseline) { Text(c.title).font(.system(size: 15, weight: .semibold)); Spacer(); Text(at(c.from)).font(.label()).monospacedDigit().foregroundStyle(Tone.soft) }
                                        Text(c.gist).font(.system(size: 14)).lineSpacing(2).foregroundStyle(Tone.soft)
                                    }
                                }
                            }
                        }
                    }
                } else if let old = try? String(contentsOf: store.file(id, "old-summary.md"), encoding: .utf8) {
                    HStack { Text(L("Önceki özet", "Earlier summary")).font(.label()).foregroundStyle(Tone.soft); Spacer(); Button(L("Yeniden özetle", "Summarise again")) { pipe.enqueue(id) }.disabled(pipe.busy(id)) }
                    Text(Export.markdown(old)).font(.system(size: 15)).lineSpacing(3).textSelection(.enabled)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(Prefs.shared.mind == .off ? L("Özet kapalı. Ayarlar'da Motorlar'dan açabilirsin.", "Summaries are off. Turn them on in Settings → Engines.") : L("Bu kayıt henüz özetlenmedi.", "This recording hasn't been summarised yet.")).font(.system(size: 18))
                        Button(L("Özetle", "Summarise")) { pipe.enqueue(id) }.controlSize(.large).buttonStyle(.borderedProminent).tint(Tone.red).disabled(pipe.busy(id) || Prefs.shared.mind == .off)
                    }
                }
                if let n = store.record(id)?.notes, !n.isEmpty {
                    section(L("Notların", "Your notes")) { ForEach(n) { x in Text(x.text).font(.system(size: 15)).padding(.vertical, 5) } }
                }
                if Prefs.shared.mind != .off { Ask(id: id, t: t, lit: $lit, go: go) }
            }
            .padding(.leading, 44).padding(.trailing, 28).padding(.top, 14).padding(.bottom, 40).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func at(_ n: Int) -> String { t.utterances.first { $0.id == n }.map { clock($0.start) } ?? "" }
    private func reach(_ c: Chapter, _ s: Summary) -> [Int] {
        let next = s.chapters.map(\.from).filter { $0 > c.from }.min() ?? .max
        return t.utterances.map(\.id).filter { $0 >= c.from && $0 < next }
    }
    @ViewBuilder private func section<C: View>(_ h: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(h).font(.title(23)).padding(.bottom, 4); c() }
    }
    @ViewBuilder private func list(_ h: String, _ p: [Kit.Point], check: Bool = false) -> some View {
        if !p.isEmpty {
            section(h) {
                ForEach(p) { x in
                    Row(ids: x.evidence, lit: $lit, go: { if let f = x.evidence.first { go(f) } }) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            if check {
                                Button { toggle(x) } label: { Image(systemName: x.done == true ? "checkmark.square.fill" : "square").foregroundStyle(x.done == true ? Tone.soft : Tone.ink) }
                                    .buttonStyle(.plain).accessibilityLabel(x.done == true ? L("Yapıldı", "Done") : L("Yapılacak", "To do"))
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(x.text).font(.system(size: 15)).lineSpacing(2).strikethrough(x.done == true).foregroundStyle(x.done == true ? Tone.soft : Tone.ink)
                                let by = [x.owner, x.due].compactMap { $0 }.joined(separator: ", ")
                                if !by.isEmpty { Text(by).font(.label()).foregroundStyle(Tone.soft) }
                            }
                            Spacer(minLength: 0)
                            Text(x.evidence.first.map(at) ?? "").font(.label()).monospacedDigit().foregroundStyle(Tone.soft)
                        }
                    }
                }
            }
        }
    }
    private func toggle(_ x: Kit.Point) {
        guard var s = store.summary(id), let i = s.actions.firstIndex(where: { $0.id == x.id }) else { return }
        s.actions[i].done = !(s.actions[i].done ?? false); store.set(s, id)
    }
}

/// Özet satırı: üzerine gelince kilimde yalnızca dayandığı anlar renkli kalır.
private struct Row<C: View>: View {
    var ids: [Int]; @Binding var lit: [Int]; var go: () -> Void; @ViewBuilder var content: C
    @State private var over = false
    var body: some View {
        content.padding(.vertical, 7).padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
            .background(over ? Tone.card : .clear, in: .rect(cornerRadius: 8)).padding(.horizontal, -10)
            .contentShape(Rectangle()).onTapGesture(perform: go)
            .onHover { over = $0; if $0 { lit = ids } else if lit == ids { lit = [] } }
            .accessibilityAction(.default, go).help(L("Tıkla, o ana git", "Click to go to that moment"))
    }
}

private struct Ask: View {
    let id: UUID, t: Transcript
    @Binding var lit: [Int]
    var go: (Int) -> Void
    @Environment(Pipeline.self) private var pipe
    @State private var q = ""
    @State private var asked = ""
    @State private var a = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Sor", "Ask")).font(.title(23))
            TextField(L("Bu konuşmada…", "About this conversation…"), text: $q).textFieldStyle(.plain).font(.system(size: 15)).disabled(busy)
                .padding(.horizontal, 13).padding(.vertical, 11).background(Tone.card, in: .rect(cornerRadius: 10)).onSubmit(ask)
            if !asked.isEmpty {
                Text(asked).font(.system(size: 15, weight: .semibold))
                Text(cited).font(.system(size: 15)).lineSpacing(3).textSelection(.enabled).tint(Tone.red)
                    .environment(\.openURL, OpenURLAction { u in if let n = Int(u.lastPathComponent) { lit = [n]; go(n) }; return .handled })
                if busy, a.isEmpty { Text(L("Transkript okunuyor…", "Reading the transcript…")).font(.label()).foregroundStyle(Tone.soft) }
            }
        }
    }
    /// [#12] → tıklanabilir saat.
    private var cited: AttributedString {
        var out = AttributedString(), rest = Substring(a)
        while let m = rest.firstMatch(of: #/\[?#(\d+)\]?/#) {
            out += AttributedString(String(rest[..<m.range.lowerBound]))
            if let n = Int(m.1), let u = t.utterances.first(where: { $0.id == n }) { var l = AttributedString(clock(u.start)); l.link = URL(string: "soz://a/\(n)"); out += l }
            rest = rest[m.range.upperBound...]
        }
        return out + AttributedString(String(rest))
    }
    private func ask() {
        let x = q.trimmingCharacters(in: .whitespaces); guard !x.isEmpty, !busy else { return }
        asked = x; a = ""; q = ""; busy = true
        Task {
            do { try await pipe.ask(x, id) { s in Task { @MainActor in a += s } } } catch { a = error.localizedDescription }
            busy = false
        }
    }
}

// MARK: sözler

private struct Lines: View {
    let id: UUID, t: Transcript, player: Player, lit: [Int]
    @Binding var jump: Int?
    @State private var follow = true
    private var now: Int? { player.time > 0 ? t.utterances.last { $0.start <= player.time + 0.05 }?.id : nil }

    var body: some View {
        let now = now, bright = Set(lit)
        ScrollViewReader { s in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(t.utterances.enumerated()), id: \.element.id) { i, u in
                        Line(id: id, u: u, name: i > 0 && t.utterances[i - 1].speaker == u.speaker ? nil : t.name(of: u.speaker),
                             dye: Dye.of(u.speaker, in: t.speakers), time: u.id == now ? player.time : nil, dim: !bright.isEmpty && !bright.contains(u.id), first: i == 0) { player.play(from: $0) }
                            .id(u.id)
                    }
                }
                .padding(.leading, 26).padding(.trailing, 44).padding(.top, 14).padding(.bottom, 60)
            }
            .task { if let j = Shot.lit.first { try? await Task.sleep(for: .seconds(0.5)); s.scrollTo(j, anchor: .center) } }
            .onChange(of: jump) { if let j = jump { withAnimation(.easeInOut(duration: 0.3)) { s.scrollTo(j, anchor: .center) }; jump = nil } }
            .onChange(of: now) { if player.playing, let n = now { withAnimation(.easeInOut(duration: 0.3)) { s.scrollTo(n, anchor: .center) } } }
        }
    }
}

private struct Line: View {
    let id: UUID, u: Utterance, name: String?, dye: Dye, time: Double?, dim: Bool, first: Bool
    var play: (Double) -> Void
    @Environment(Store.self) private var store
    @State private var over = false
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(clock(u.start)).font(.label()).monospacedDigit().foregroundStyle(Tone.soft).frame(width: 52, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                if let name { Text(name).font(.system(size: 14, weight: .bold)).foregroundStyle(dye.ink) }
                if editing {
                    TextField("", text: $draft, axis: .vertical).textFieldStyle(.plain).font(.system(size: 16)).lineSpacing(4).padding(10).background(Tone.card, in: .rect(cornerRadius: 8)).onSubmit(save)
                    HStack { Button(L("Kaydet", "Save"), action: save); Button(L("Vazgeç", "Cancel")) { editing = false } }.controlSize(.small)
                } else {
                    Text(text).font(.system(size: 16)).lineSpacing(4).tint(Tone.ink)
                        .environment(\.openURL, OpenURLAction { x in if let n = Int(x.lastPathComponent), n < u.words.count { play(u.words[n].s) }; return .handled })
                    let fixed = u.edited == nil ? u.words.filter { $0.was != nil } : []
                    if over, !fixed.isEmpty {
                        Text(L("İlk duyulan: ", "First heard as: ") + fixed.map { "\($0.was!) → \($0.t.trimmingCharacters(in: .whitespaces))" }.joined(separator: ", ")).font(.label()).foregroundStyle(Tone.soft)
                    }
                }
            }
            Spacer(minLength: 0)
            Button { draft = u.text; editing = true } label: { Image(systemName: "pencil").frame(width: 26, height: 26).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(Tone.soft).opacity(over && !editing ? 1 : 0).help(L("Düzelt", "Edit")).accessibilityLabel(L("Bu sözü düzelt", "Edit this line"))
        }
        .padding(.top, first ? 0 : name == nil ? 5 : 16).padding(.bottom, 3)
        .opacity(dim ? 0.28 : 1).onHover { over = $0 }
        .contextMenu {
            Button(L("Kopyala", "Copy")) { Export.copy(u.text) }
            Menu(L("Bunu söyleyen", "Said by")) { ForEach(store.transcript(id)?.speakers ?? []) { p in Button(p.label) { change { $0.speaker = p.id } } } }
        }
    }

    /// Her kelime tıklanabilir; emin olunmayanlar noktalı, bağlamdan düzeltilenler renkli çizgili.
    private var text: AttributedString {
        if u.edited != nil { return AttributedString(u.text) }
        var out = AttributedString()
        for (i, w) in u.words.enumerated() {
            var a = AttributedString(w.t.trimmingCharacters(in: .whitespaces))
            if i > 0, w.t.hasPrefix(" ") { out += AttributedString(" ") }
            a.link = URL(string: "soz://w/\(i)"); a.foregroundColor = Tone.ink; a.underlineStyle = Text.LineStyle(pattern: .solid, color: .clear)
            if w.was != nil { a.underlineStyle = Text.LineStyle(pattern: .solid, color: dye.fill) }
            else if w.p < 0.3 { a.underlineStyle = Text.LineStyle(pattern: .dot, color: Tone.soft) }
            if let t = time, w.s <= t + 0.05, t < w.e + 0.15 { a.backgroundColor = Color(dye.pale).opacity(0.55); }
            out += a
        }
        return out
    }
    private func change(_ f: (inout Utterance) -> Void) {
        guard var t = store.transcript(id), let i = t.utterances.firstIndex(where: { $0.id == u.id }) else { return }
        f(&t.utterances[i]); store.set(t, id)
    }
    private func save() {
        editing = false
        let n = draft.trimmingCharacters(in: .whitespacesAndNewlines); guard !n.isEmpty, n != u.text else { return }
        // Yanlış duyulmuş bir kelimeyi düzelttiysen sözlüğe girer; sonraki kayıtta baştan doğru duyulur.
        let old = Set(Sounding.words(u.text))
        for w in n.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }).map(String.init)
        where w.count > 3 && !old.contains(Sounding.words(w).joined()) && old.contains(where: { $0.count > 2 && Sounding.near($0, w) }) { Prefs.shared.learn(w) }
        change { $0.edited = n }
    }
}

// MARK: dışa aktarma

@MainActor enum Export {
    static func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }
    static func transcript(_ r: Record, _ t: Transcript?) -> String {
        guard let t else { return "" }
        return t.utterances.map { "**\(t.name(of: $0.speaker))** (\(clock($0.start))): \($0.text)" }.joined(separator: "\n\n")
    }
    static func summary(_ r: Record, _ t: Transcript?, _ s: Summary?) -> String {
        guard let s else { return "" }
        func at(_ p: Kit.Point) -> String { p.evidence.first.flatMap { n in t?.utterances.first { $0.id == n } }.map { " (\(clock($0.start)))" } ?? "" }
        func sec(_ h: String, _ p: [Kit.Point], _ box: Bool = false) -> String {
            p.isEmpty ? "" : "\n\n## \(h)\n\n" + p.map { "- \(box ? ($0.done == true ? "[x] " : "[ ] ") : "")\($0.text)\([$0.owner, $0.due].compactMap { $0 }.isEmpty ? "" : " — " + [$0.owner, $0.due].compactMap { $0 }.joined(separator: ", "))\(at($0))" }.joined(separator: "\n")
        }
        return "# \(r.name)\n\n\(r.date.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: Lang.locale)))\n\n\(s.gist)"
            + sec(L("Yapılacaklar", "To do"), s.actions, true) + sec(L("Kararlar", "Decisions"), s.decisions) + sec(L("Açık kalanlar", "Open questions"), s.questions)
            + (s.chapters.isEmpty ? "" : "\n\n## " + L("Akış", "How it went") + "\n\n" + s.chapters.map { "**\($0.title)**: \($0.gist)" }.joined(separator: "\n\n"))
    }
    static func save(_ r: Record, _ t: Transcript?, _ s: Summary?) {
        let p = NSSavePanel(); p.nameFieldStringValue = r.name.replacingOccurrences(of: "/", with: "-") + ".md"
        guard p.runModal() == .OK, let u = p.url else { return }
        let head = s == nil ? "# \(r.name)" : summary(r, t, s)
        try? Data((head + "\n\n## " + L("Konuşma", "Transcript") + "\n\n" + transcript(r, t) + "\n").utf8).write(to: u)
    }
    static func markdown(_ s: String) -> AttributedString {
        var out = AttributedString()
        var blank = true
        for l in s.components(separatedBy: "\n") {
            // Başlık ve tarih sayfanın üstünde zaten var.
            if l.hasPrefix("# ") || (l.hasPrefix("*") && l.hasSuffix("*") && !l.hasPrefix("**") && blank) { continue }
            let empty = l.trimmingCharacters(in: .whitespaces).isEmpty; if empty && blank { continue }; blank = empty
            let head = l.hasPrefix("#"), body = l.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
            var a = (try? AttributedString(markdown: head ? body : l, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(l)
            if head { a.font = .title(21) }
            out += a + AttributedString("\n")
        }
        return out
    }
}
