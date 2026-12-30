import SwiftUI
import Kit

/// Kayıt sürerken: kilim gözünün önünde dokunur.
struct LoomView: View {
    var done: (UUID) -> Void
    @Environment(Desk.self) private var desk
    @Environment(Projects.self) private var projects
    @State private var draft = ""
    @FocusState private var writing: Bool

    var body: some View {
        @Bindable var desk = desk
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                TextField(L("Toplantının adı (boş bırakırsan özetten gelir)", "Meeting name (leave empty to take it from the summary)"), text: $desk.title)
                    .textFieldStyle(.plain).font(.title(28)).padding(.top, 8)
                Menu(desk.project ?? L("Projesiz", "No project")) {
                    ForEach(projects.names, id: \.self) { p in Button(p) { desk.project = p } }
                    if desk.project != nil { Divider(); Button(L("Projesiz", "No project")) { desk.project = nil } }
                }.menuStyle(.borderlessButton).fixedSize().font(.label(14)).padding(.top, 18).padding(.trailing, 20).opacity(projects.names.isEmpty ? 0 : 1)
                Text(clock(desk.elapsed)).font(.title(112)).monospacedDigit().contentTransition(.numericText())
                    .lineLimit(1).fixedSize().padding(.top, -22)
            }
            GeometryReader { g in
                let k = max(6, (g.size.height / 41).rounded()), n = Int(g.size.width / k), c = desk.cloth(columns: n, rows: Int(g.size.height / k))
                ZStack(alignment: .leading) {
                    // Tezgâhtaki boş çözgü ipleri
                    Canvas { x, s in
                        var p = Path(); for i in stride(from: 9.0, to: s.width - 9, by: k) { p.addRect(CGRect(x: i, y: 0, width: 1, height: s.height)) }
                        x.fill(p, with: .color(Tone.line))
                    }
                    if !c.columns.isEmpty { Weave(cloth: c, knot: k).frame(width: max(24, CGFloat(c.columns.count) * k)) }
                }
            }
            .frame(minHeight: 216, maxHeight: 420)
            HStack(spacing: 36) {
                Voice(name: desk.muted ? L("Mikrofonun kapalı", "Your mic is muted") : L("Sen", "You"), detail: desk.micName, level: desk.muted ? 0 : desk.mic, color: Tone.red)
                Voice(name: L("Karşı taraf", "Other side"), detail: desk.deaf ? L("Ses çalıyor ama bize ulaşmıyor", "Sound is playing but not reaching us") : L("Bilgisayarın sesi", "Computer sound"), level: desk.system, color: Color(Dye.others[0].main))
                if desk.deaf {
                    Button(L("İzni aç", "Allow access")) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!) }
                }
            }
            .padding(.top, 24)
            HStack(alignment: .top, spacing: 44) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField(L("Not düş; zamanı kendiliğinden işaretlenir", "Write a note; the time is marked for you"), text: $draft).textFieldStyle(.plain).font(.system(size: 17)).focused($writing)
                        .onSubmit { desk.note(draft); draft = ""; writing = true }
                        .padding(.horizontal, 14).frame(height: 44).background(Tone.card, in: .rect(cornerRadius: 11))
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(desk.notes.reversed()) { n in
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(clock(n.at)).font(.label()).monospacedDigit().foregroundStyle(Tone.soft).frame(width: 52, alignment: .leading)
                                    Text(n.text).font(.system(size: 15))
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(minHeight: 60, maxHeight: 190)
                }
                VStack(alignment: .trailing, spacing: 14) {
                    Button { if let id = desk.finish() { done(id) } } label: {
                        HStack(spacing: 12) { RoundedRectangle(cornerRadius: 3).frame(width: 13, height: 13); Text(L("Bitir", "Stop")).font(.title(25)) }
                            .foregroundStyle(Tone.wall).padding(.horizontal, 34).frame(height: 58).background(Tone.ink, in: .capsule)
                    }.buttonStyle(Press()).help(L("Kaydı bitir (⌘R)", "Stop recording (⌘R)"))
                    Toggle(L("Mikrofonum kapalı", "Mute my mic"), isOn: $desk.muted)
                    Toggle(L("Odada benden başkası da var", "Others are in the room with me"), isOn: $desk.room)
                }
                .toggleStyle(.switch).controlSize(.small).font(.label(14))
            }
            .padding(.top, 34)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 44).padding(.top, 44).padding(.bottom, 28).frame(maxWidth: 1240).frame(maxWidth: .infinity)
    }
}

private struct Voice: View {
    var name: String, detail: String, level: Double, color: Color
    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 2) {
                ForEach(0..<14, id: \.self) { i in
                    Rectangle().fill(Double(i) / 14 < level ? color : Tone.line).frame(width: 5, height: CGFloat(8 + min(i, 13 - i) * 3))
                }
            }.frame(height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.label(15, .semibold)); Text(detail).font(.label()).foregroundStyle(Tone.soft).lineLimit(1)
            }
        }
    }
}
