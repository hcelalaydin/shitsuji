import SwiftUI
import Kit

/// Duvara asılı kayıtlar. Uzun toplantı uzun kilimdir.
struct ShelfView: View {
    var open: (UUID) -> Void
    var enter: (String) -> Void
    @Environment(Store.self) private var store
    @Environment(Desk.self) private var desk
    @Environment(Prefs.self) private var prefs
    @State private var query = Shot.query
    /// Sonuçları gelmiş son arama; yazarken önceki sonuçlar yerinde kalır.
    @State private var asked = ""
    @State private var found: [UUID: [Scout.Hit]] = [:]

    private var months: [(String, [Record])] {
        let f = Date.FormatStyle(locale: Lang.locale).month(.wide).year()
        var out: [(String, [Record])] = []
        for r in store.records where matches(r) {
            let k = r.date.formatted(f)
            if out.last?.0 == k { out[out.count - 1].1.append(r) } else { out.append((k, [r])) }
        }
        return out
    }
    private func matches(_ r: Record) -> Bool {
        asked.isEmpty || r.title.localizedStandardContains(asked) || found[r.id] != nil
    }
    private func search() async {
        guard query.count > 1 else { asked = ""; found = [:]; return }
        try? await Task.sleep(for: .milliseconds(150))          // yazmayı bitirsin
        guard !Task.isCancelled else { return }
        let q = query, hits = await Scout.shared.find(q, in: store.records.map { ($0.id, store.file($0.id, "transcript.json")) })
        guard !Task.isCancelled else { return }
        found = hits; asked = q
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if store.records.isEmpty { Empty() }
                    else {
                        header
                        if prefs.byProject, asked.isEmpty { ProjectShelf(open: open, enter: enter) } else {
                        let months = months, first = asked.isEmpty ? store.records.first?.id : nil
                        let longest = min(9_000, store.records.map(\.duration).max() ?? 1)
                        ForEach(months, id: \.0) { m in
                            Text(m.0).font(.label(13, .semibold)).foregroundStyle(Tone.soft).padding(.top, 18).padding(.bottom, 14)
                            ForEach(m.1) { r in
                                Strip(r: r, hero: r.id == first, share: 0.22 + 0.78 * (min(r.duration, longest) / longest).squareRoot(), hits: found[r.id] ?? [], query: asked) { open(r.id) }
                                    .padding(.bottom, r.id == first ? 40 : 30)
                            }
                        }
                        if months.isEmpty { Text(L("“\(asked)” hiçbir kayıtta geçmiyor.", "Nobody said “\(asked)” in any recording.")).foregroundStyle(Tone.soft).padding(.top, 40) }
                        }
                    }
                }
                .padding(.horizontal, 44).padding(.top, 10).padding(.bottom, 130)
                .frame(maxWidth: 1240, alignment: .leading).frame(maxWidth: .infinity)
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            RecordButton().padding(.bottom, 26)
        }
        .task { Projects.shared.refresh() }
        .task(id: "\(store.version) \(query)") { await search() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Shitsuji").font(.title(30))
            Picker(L("Diziliş", "Arrange by"), selection: Binding(get: { prefs.byProject }, set: { prefs.byProject = $0 })) { Text(L("Zaman", "Time")).tag(false); Text(L("Proje", "Project")).tag(true) }
                .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.leading, 14)
            Spacer()
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Tone.soft)
                TextField(L("Söylenen bir şeyi ara", "Search what was said"), text: $query).textFieldStyle(.plain).frame(width: 210)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(Tone.soft).accessibilityLabel(L("Aramayı temizle", "Clear search")) }
            }
            .font(.label(14)).padding(.horizontal, 12).frame(height: 34).background(Tone.card, in: .rect(cornerRadius: 9))
            SettingsLink { Image(systemName: "gearshape").font(.system(size: 15)).frame(width: 34, height: 34).background(Tone.card, in: .rect(cornerRadius: 9)) }
                .buttonStyle(.plain).help(L("Ayarlar", "Settings"))
        }
        .padding(.bottom, 14)
    }
}

private struct Strip: View {
    var r: Record, hero: Bool, share: Double, hits: [Scout.Hit], query: String
    var open: () -> Void
    @Environment(Store.self) private var store
    @Environment(Pipeline.self) private var pipe
    @Environment(Projects.self) private var projects
    @State private var over = false
    @State private var naming = false
    @State private var project = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(name).font(.title(hero ? 44 : 25)).lineLimit(hero ? 2 : 1).foregroundStyle(over ? Tone.red : Tone.ink)
                Spacer(minLength: 12)
                Text(status).font(.label()).foregroundStyle(r.problem == nil ? Tone.soft : Tone.red).lineLimit(1).monospacedDigit()
            }
            if hero, let g = store.summary(r.id)?.gist, !g.isEmpty {
                Text(g).font(.system(size: 16)).lineSpacing(3).foregroundStyle(Tone.soft).lineLimit(3).frame(maxWidth: 760, alignment: .leading)
            }
            GeometryReader { g in
                RecordWeave(id: r.id, knot: hero ? 4.5 : 3, lit: hits.isEmpty ? nil : hits.map { ($0.start - 8)...($0.end + 8) })
                    .frame(width: hero ? g.size.width : max(160, g.size.width * share))
                    .shadow(color: .black.opacity(over ? 0.22 : 0.10), radius: over ? 14 : 5, y: over ? 8 : 3)
            }
            .frame(height: hero ? 170 : 63)
            ForEach(hits.prefix(2)) { u in
                Text(mark(u.text)).font(.system(size: 14)).foregroundStyle(Tone.soft).lineLimit(1)
            }
            if hits.count > 2 { Text(L("ve \(hits.count - 2) yerde daha", "and \(hits.count - 2) more")).font(.label()).foregroundStyle(Tone.soft) }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { over = $0 }
        .animation(.easeOut(duration: 0.15), value: over)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction(.default, open)
        .contextMenu {
            if pipe.busy(r.id) { Button(L("İşlemi durdur", "Stop processing")) { pipe.cancel(r.id) } }
            else { Button(r.stage == .done ? L("Baştan dinle ve özetle", "Transcribe and summarise again") : L("Dinle ve özetle", "Transcribe and summarise")) { r.stage == .done ? pipe.redo(r.id) : pipe.enqueue(r.id) } }
            Menu(L("Proje", "Project")) { ProjectItems(ids: [r.id], current: r.project) { project = ""; naming = true } }
            Button(L("Finder'da göster", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([store.dir(r.id)]) }
            Divider()
            Button(L("Çöpe at", "Move to Trash"), role: .destructive) { pipe.cancel(r.id); store.delete(r.id) }
        }
        .popover(isPresented: $naming) { NewProject(name: $project) { projects.put([r.id], project); naming = false } }
    }

    private var name: String { r.name }
    private var status: String {
        if let w = pipe.current, w.id == r.id { return L("\(w.label), %\(Int(w.progress * 100))", "\(w.label), \(Int(w.progress * 100))%") }
        if pipe.queue.contains(r.id) { return L("Sırada", "Queued") }
        if let p = r.problem { return p }
        let f = Date.FormatStyle(locale: Lang.locale)
        return (r.project.map { $0 + "   " } ?? "") + r.date.formatted(r.title.isEmpty ? f.weekday(.wide).hour().minute() : f.day().month(.abbreviated).weekday(.abbreviated).hour().minute()) + "   " + span(r.duration)
    }
    private func mark(_ s: String) -> AttributedString {
        guard let r = s.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return AttributedString(s) }
        let from = s.index(r.lowerBound, offsetBy: -50, limitedBy: s.startIndex) ?? s.startIndex
        var a = AttributedString((from > s.startIndex ? "…" : "") + s[from..<r.lowerBound])
        var m = AttributedString(String(s[r])); m.foregroundColor = Tone.ink; m.font = .system(size: 14, weight: .bold)
        a += m; a += AttributedString(String(s[r.upperBound...])); return a
    }
}

struct RecordButton: View {
    var project: String?
    @Environment(Desk.self) private var desk
    var body: some View {
        Button { desk.start(in: project) } label: {
            HStack(spacing: 12) {
                Circle().fill(.white).frame(width: 13, height: 13)
                Text(L("Kaydet", "Record")).font(.title(25))
            }
            .foregroundStyle(.white).padding(.horizontal, 30).frame(height: 58)
            .background(Tone.red, in: .capsule)
            .shadow(color: Color(Dye.madder.deep).opacity(0.45), radius: 16, y: 8)
        }
        .buttonStyle(Press()).help(L("Kaydı başlat (⌘R)", "Start recording (⌘R)"))
    }
}

struct Press: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { c.label.scaleEffect(c.isPressed ? 0.96 : 1).animation(.easeOut(duration: 0.12), value: c.isPressed) }
}

private struct Empty: View {
    /// Boş duvarda örnek değil, desen: ilk kaydın neye benzeyeceği.
    private static let sample: Cloth = {
        var u: [Utterance] = []; var t = 4.0
        for (i, d) in [40.0, 12, 70, 9, 14, 8, 16, 95, 22, 48, 10, 12, 9, 60, 30, 14, 80].enumerated() {
            u.append(Utterance(id: i, speaker: ["me", "s1", "s2", "me", "s3"][i % 5], channel: .mic, words: [Word(t: "", s: t, e: t + d, p: 1)])); t += d + 4
        }
        return .weave(Transcript(language: "", engine: "", speakers: ["me", "s1", "s2", "s3"].map { Person(id: $0, name: "") }, utterances: u), nil, duration: t, columns: 216, rows: 41)
    }()
    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Text(L("Her konuşma\nbir dokuma bırakır.", "Every conversation\nleaves a weave.")).font(.title(62)).lineSpacing(-6)
            Weave(cloth: Self.sample, knot: 5).frame(height: 205)
            Text(L("Kaydet'e bas ve konuş. Senin sözlerin kök boya kırmızısı, karşı taraf başka renkler. Ses, transkript ve özet bu Mac'ten çıkmaz.", "Press Record and talk. Your words are madder red, everyone else gets another colour. Audio, transcript and summary stay on this Mac."))
                .font(.system(size: 17)).lineSpacing(4).foregroundStyle(Tone.soft).frame(maxWidth: 560, alignment: .leading)
        }
        .padding(.top, 34)
    }
}
