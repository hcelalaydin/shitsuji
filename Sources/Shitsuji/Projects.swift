import SwiftUI
import Kit

/// Projeler ayrı bir yerde tutulmaz; her kayıt kendi projesinin adını taşır. Kaydı kalmayan proje kendiliğinden biter.
@MainActor @Observable
final class Projects {
    static let shared = Projects()
    /// Yerleştirilmemiş kayıtlar için, sözlerinden çıkarılan tahmin. Kullanıcı onaylayana dek yalnızca öneridir.
    private(set) var guesses: [UUID: String] = [:]
    /// Adı konmamış kayıtlar listede tanınsın diye konuşmadan bir cümle.
    private(set) var snips: [UUID: String] = [:]
    @ObservationIgnored private var bags: [UUID: Sorter.Bag] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    private let store = Store.shared

    var names: [String] {
        var last: [String: Date] = [:]
        for r in store.records { if let p = r.project { last[p] = max(last[p] ?? .distantPast, r.date) } }
        return last.sorted { $0.value > $1.value }.map(\.key)
    }
    func records(_ p: String) -> [Record] { store.records.filter { $0.project == p } }

    func put(_ ids: [UUID], _ p: String?) {
        let p = p?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Aynı adın büyük/küçük harfli ikizi açılmaz.
        let q = p.flatMap { p in p.isEmpty ? nil : names.first { $0.localizedCaseInsensitiveCompare(p) == .orderedSame } ?? p }
        for id in ids { store.update(id) { $0.project = q } }
        refresh()
    }
    /// Var olan bir projenin adı verilirse ikisi birleşir. Sonuçtaki adı döndürür.
    @discardableResult func rename(_ a: String, _ b: String) -> String {
        let t = b.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty, a != t else { return a }
        let b = names.first { $0 != a && $0.localizedCaseInsensitiveCompare(t) == .orderedSame } ?? t
        for r in records(a) { store.update(r.id) { $0.project = b } }
        refresh(); return b
    }

    func refresh() {
        guard task == nil else { again = true; return }
        let known = Dictionary(uniqueKeysWithValues: store.records.compactMap { r in r.project.map { (r.id, $0) } })
        let need = store.records.filter { bags[$0.id] == nil && $0.stage != .recorded }.map { ($0.id, $0.title, store.file($0.id, "transcript.json")) }
        let have = bags, all = Set(store.records.map(\.id))
        task = Task {
            let (b, g, q) = await Task.detached(priority: .utility) { () -> ([UUID: Sorter.Bag], [UUID: String], [UUID: String]) in
                var b = have.filter { all.contains($0.key) }, q: [UUID: String] = [:]
                for (id, title, u) in need {
                    if let d = try? Data(contentsOf: u), let t = try? Store.decoder.decode(Transcript.self, from: d) {
                        b[id] = Sorter.bag(t, title: title)
                        // Selamlaşmayı geç: ilk çeyrekteki en uzun söz konuyu daha iyi anlatır.
                        if title.isEmpty, let u = t.utterances.prefix(max(1, t.utterances.count / 4)).max(by: { $0.text.count < $1.text.count }) { q[id] = String(u.text.prefix(110)) }
                    }
                }
                return (b, Sorter.guess(b, known: known), q)
            }.value
            bags = b; if !q.isEmpty { snips.merge(q) { $1 } }; if g != guesses { guesses = g }
            task = nil
            if again { again = false; refresh() }
        }
    }
    @ObservationIgnored private var again = false
}

/// Bir kaydı projeye koyan menü. Tahmin varsa soru işaretiyle görünür; tıklayınca onaylanır.
struct ProjectMenu: View {
    let ids: [UUID]
    var current: String?
    var plain = false
    @Environment(Projects.self) private var projects
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        HStack(spacing: 6) {
            if current == nil, ids.count == 1, let g = projects.guesses[ids[0]] {
                Button { projects.put(ids, g) } label: { chip(g + "?", strong: true) }.buttonStyle(.plain).help(L("Sözlerinden tahmin edildi; doğruysa tıkla", "Guessed from what was said; click if it's right"))
            }
            Menu { ProjectItems(ids: ids, current: current) { name = ""; naming = true } } label: { chip(current ?? L("Projeye koy", "Add to project"), strong: current != nil) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        }
        .popover(isPresented: $naming) { NewProject(name: $name) { projects.put(ids, name); naming = false } }
    }
    private func chip(_ s: String, strong: Bool) -> some View {
        Text(s).font(.label(13, strong ? .semibold : .medium)).foregroundStyle(strong ? Tone.ink : Tone.soft).lineLimit(1)
            .padding(.horizontal, 10).frame(height: 26).background(Tone.card, in: .rect(cornerRadius: 7)).contentShape(Rectangle())
    }
}

struct NewProject: View {
    @Binding var name: String
    var save: () -> Void
    var body: some View {
        HStack { TextField(L("Proje adı", "Project name"), text: $name).textFieldStyle(.roundedBorder).frame(width: 200).onSubmit(save)
            Button(L("Oluştur", "Create"), action: save).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty) }.padding(14)
    }
}

/// Bağlam menülerinde de kullanılan satırlar.
struct ProjectItems: View {
    let ids: [UUID]
    var current: String?
    var new: () -> Void
    @Environment(Projects.self) private var projects
    var body: some View {
        ForEach(projects.names, id: \.self) { p in
            Button { projects.put(ids, p) } label: { if p == current { Label(p, systemImage: "checkmark") } else { Text(p) } }
        }
        if !projects.names.isEmpty { Divider() }
        Button(L("Yeni proje…", "New project…"), action: new)
        if current != nil { Button(L("Projeden çıkar", "Remove from project")) { projects.put(ids, nil) } }
    }
}

/// Bir projenin bütün kilimleri, dokundukları sırayla uç uca: projenin yolluğu.
struct Runner: View {
    var records: [Record], height: CGFloat = 63, knot: CGFloat = 3
    var open: (UUID) -> Void
    @State private var over: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            GeometryReader { g in
                let r = records.sorted { $0.date < $1.date }, w = widths(r, g.size.width)
                HStack(spacing: 2) {
                    ForEach(Array(r.enumerated()), id: \.element.id) { i, x in
                        RecordWeave(id: x.id, knot: knot).frame(width: w[i]).opacity(over == nil || over == x.id ? 1 : 0.35)
                            .contentShape(Rectangle()).onTapGesture { open(x.id) }.onHover { over = $0 ? x.id : over == x.id ? nil : over }
                            .accessibilityElement().accessibilityLabel(x.name).accessibilityAddTraits(.isButton).accessibilityAction(.default) { open(x.id) }
                    }
                }
                .shadow(color: .black.opacity(0.10), radius: 5, y: 3)
            }
            .frame(height: height)
            let x = records.first { $0.id == over }
            Text(x.map { $0.name + "   " + $0.date.formatted(Date.FormatStyle(locale: Lang.locale).day().month(.wide)) + "   " + span($0.duration) } ?? " ")
                .font(.label()).foregroundStyle(Tone.soft).lineLimit(1)
        }
        .animation(.easeOut(duration: 0.15), value: over)
    }
    /// Uzun toplantı geniş yer tutar; en kısası da tıklanabilecek kadar kalır.
    private func widths(_ r: [Record], _ full: CGFloat) -> [CGFloat] {
        let k = r.map { CGFloat(max(60, $0.duration).squareRoot()) }, sum = k.reduce(0, +)
        let room = full - CGFloat(max(0, r.count - 1)) * 2, use = min(room, sum * 9), least = min(26, room / CGFloat(max(1, r.count)))
        let flex = use - least * CGFloat(r.count)
        return k.map { least + max(0, flex) * $0 / max(1, sum) }
    }
}

/// Proje sayfası: yolluk, bütün toplantılardan toplanan açık işler ve kararlar.
struct ProjectView: View {
    let name: String
    var back: () -> Void, open: (UUID) -> Void, moved: (String) -> Void
    @Environment(Store.self) private var store
    @Environment(Projects.self) private var projects
    @Environment(Desk.self) private var desk
    @State private var title = ""
    @State private var showDone = false

    private struct Mark: Identifiable { var r: Record; var p: Kit.Point; var id: String { r.id.uuidString + p.id.uuidString } }

    var body: some View {
        let rs = projects.records(name)
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Button(action: back) { Image(systemName: "arrow.left").font(.system(size: 17, weight: .semibold)).frame(width: 34, height: 34).contentShape(Rectangle()) }
                            .buttonStyle(.plain).keyboardShortcut(.cancelAction).help(L("Kayıtlara dön (esc)", "Back to recordings (esc)")).accessibilityLabel(L("Kayıtlara dön", "Back to recordings"))
                        TextField(name, text: $title).textFieldStyle(.plain).font(.title(44)).onSubmit(rename).help(L("Adı değiştirmek için yaz ve Enter'a bas", "Type a new name and press Enter"))
                        Text(tally(rs)).font(.label(14)).foregroundStyle(Tone.soft).monospacedDigit().fixedSize()
                    }
                    Runner(records: rs, height: 136, knot: 4, open: open).padding(.top, 14)
                    HStack(alignment: .top, spacing: 48) {
                        VStack(alignment: .leading, spacing: 30) { work(rs); settled(rs); if bare(rs) { missing(rs) } }.frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("Toplantılar", "Meetings")).font(.title(23)).padding(.bottom, 4)
                            ForEach(rs) { r in ProjectLine(r: r) { open(r.id) } }
                        }.frame(width: 380, alignment: .leading)
                    }.padding(.top, 26)
                }
                .padding(.horizontal, 44).padding(.top, 10).padding(.bottom, 130).frame(maxWidth: 1240, alignment: .leading).frame(maxWidth: .infinity)
            }
            RecordButton(project: name).padding(.bottom, 26)
        }
        .onAppear { title = name }
        .onChange(of: rs.isEmpty) { if rs.isEmpty { back() } }
    }

    private func rename() { let t = title.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty, t != name else { title = name; return }; moved(projects.rename(name, t)) }
    private func marks(_ rs: [Record], _ k: KeyPath<Summary, [Kit.Point]>) -> [Mark] { rs.flatMap { r in (store.summary(r.id)?[keyPath: k] ?? []).map { Mark(r: r, p: $0) } } }
    private func bare(_ rs: [Record]) -> Bool { rs.contains { store.summary($0.id) == nil } }

    @ViewBuilder private func work(_ rs: [Record]) -> some View {
        let all = marks(rs, \.actions), left = all.filter { $0.p.done != true }, done = all.count - left.count
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("Yapılacaklar", "To do")).font(.title(23)); Spacer()
                    if done > 0 { Button(showDone ? L("Bitenleri gizle", "Hide done") : L("\(done) biten", "\(done) done")) { showDone.toggle() }.buttonStyle(.plain).font(.label()).foregroundStyle(Tone.soft) }
                }.padding(.bottom, 4)
                ForEach(showDone ? all : left) { m in line(m, check: true) }
                if left.isEmpty, !showDone { Text(L("Açık iş kalmadı.", "Nothing left to do.")).font(.system(size: 15)).foregroundStyle(Tone.soft) }
            }
        }
    }
    @ViewBuilder private func settled(_ rs: [Record]) -> some View {
        let all = marks(rs, \.decisions)
        if !all.isEmpty { VStack(alignment: .leading, spacing: 4) { Text(L("Kararlar", "Decisions")).font(.title(23)).padding(.bottom, 4); ForEach(all) { line($0, check: false) } } }
    }
    private func missing(_ rs: [Record]) -> some View {
        let n = rs.filter { store.summary($0.id) == nil }
        return VStack(alignment: .leading, spacing: 10) {
            Text(L("\(n.count) toplantının yeni özeti yok; işleri ve kararları burada görünmüyor.", "Meetings without a summary: \(n.count). Their tasks and decisions don't show up here.")).font(.system(size: 15)).foregroundStyle(Tone.soft)
            Button(L("Hepsini özetle", "Summarise all")) { for r in n.reversed() { Pipeline.shared.enqueue(r.id) } }.disabled(Prefs.shared.mind == .off || n.allSatisfy { Pipeline.shared.busy($0.id) })
        }
    }
    private func line(_ m: Mark, check: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if check {
                Button { toggle(m) } label: { Image(systemName: m.p.done == true ? "checkmark.square.fill" : "square").foregroundStyle(m.p.done == true ? Tone.soft : Tone.ink) }
                    .buttonStyle(.plain).accessibilityLabel(m.p.done == true ? L("Yapıldı", "Done") : L("Yapılacak", "To do"))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(m.p.text).font(.system(size: 15)).lineSpacing(2).strikethrough(m.p.done == true).foregroundStyle(m.p.done == true ? Tone.soft : Tone.ink)
                Text(([m.p.owner, m.p.due].compactMap { $0 } + [m.r.name]).joined(separator: ", ")).font(.label()).foregroundStyle(Tone.soft).lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(m.r.date.formatted(Date.FormatStyle(locale: Lang.locale).day().month(.abbreviated))).font(.label()).foregroundStyle(Tone.soft)
        }
        .padding(.vertical, 7).contentShape(Rectangle()).onTapGesture { open(m.r.id) }
    }
    private func toggle(_ m: Mark) {
        guard var s = store.summary(m.r.id), let i = s.actions.firstIndex(where: { $0.id == m.p.id }) else { return }
        s.actions[i].done = !(s.actions[i].done ?? false); store.set(s, m.r.id)
    }
}

func tally(_ rs: [Record]) -> String { L("\(rs.count) kayıt   ", "\(rs.count) \(rs.count == 1 ? "recording" : "recordings")   ") + span(rs.reduce(0) { $0 + $1.duration }) }

/// Tek satırlık kayıt: adı, günü, projesi.
struct ProjectLine: View {
    var r: Record, menu = false
    var open: () -> Void
    @Environment(Projects.self) private var projects
    @State private var over = false
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(r.title.isEmpty ? projects.snips[r.id].map { "“\($0)…”" } ?? r.name : r.title)
                .font(.system(size: 15, weight: r.title.isEmpty ? .regular : .medium)).lineLimit(1).foregroundStyle(over ? Tone.red : r.title.isEmpty ? Tone.soft : Tone.ink)
            Spacer(minLength: 8)
            if menu { ProjectMenu(ids: [r.id], current: r.project) }
            Text(r.date.formatted(Date.FormatStyle(locale: Lang.locale).day().month(.abbreviated)) + "   " + span(r.duration)).font(.label()).monospacedDigit().foregroundStyle(Tone.soft)
                .frame(width: menu ? 130 : nil, alignment: .trailing)
        }
        .padding(.vertical, menu ? 5 : 7).contentShape(Rectangle()).onTapGesture(perform: open).onHover { over = $0 }
        .accessibilityElement(children: menu ? .contain : .combine).accessibilityAction(.default, open)
    }
}

/// Rafın projelere göre dizilişi.
struct ProjectShelf: View {
    var open: (UUID) -> Void, enter: (String) -> Void
    @Environment(Store.self) private var store
    @Environment(Projects.self) private var projects

    var body: some View {
        let names = projects.names, loose = store.records.filter { $0.project == nil }
        ForEach(names, id: \.self) { p in
            let rs = projects.records(p)
            VStack(alignment: .leading, spacing: 9) {
                Button { enter(p) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(p).font(.title(34)).lineLimit(1); Spacer(minLength: 12)
                        Text(tally(rs)).font(.label()).foregroundStyle(Tone.soft).monospacedDigit()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(L("Projeyi aç", "Open project"))
                Runner(records: rs, height: 81, open: open)
            }.padding(.bottom, 24)
        }
        if names.isEmpty { Start() }
        if !loose.isEmpty {
            let hints = loose.filter { projects.guesses[$0.id] != nil }
            HStack(alignment: .firstTextBaseline) {
                Text(names.isEmpty ? L("Kayıtlar", "Recordings") : L("Projesi olmayanlar", "Not in a project")).font(.title(23)); Spacer()
                if hints.count > 1 { Button(L("\(hints.count) tahmini onayla", "Confirm \(hints.count) guesses")) { let g = projects.guesses; for (p, x) in Dictionary(grouping: hints, by: { g[$0.id]! }) { projects.put(x.map(\.id), p) } } }
            }.padding(.top, 14).padding(.bottom, 8)
            ForEach(loose) { r in ProjectLine(r: r, menu: true) { open(r.id) } }
        }
    }
}

/// Henüz proje yokken.
private struct Start: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Kayıtları projelere ayır", "Sort recordings into projects")).font(.title(34))
            Text(L("Bir projeye birkaç kayıt koyman yeter; benzer konuşmalar için proje kendiliğinden önerilir.", "Put a few recordings into a project and similar conversations get a suggestion on their own.")).font(.system(size: 16)).foregroundStyle(Tone.soft)
        }.padding(.top, 10).padding(.bottom, 18)
    }
}
