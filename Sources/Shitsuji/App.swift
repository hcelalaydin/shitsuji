import AVFoundation
import SwiftUI
import Kit

@main
struct ShitsujiApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @State private var store = Store.shared
    @State private var pipe = Pipeline.shared
    @State private var desk = Desk.shared
    @State private var prefs = Prefs.shared
    @State private var projects = Projects.shared

    var body: some Scene {
        Window("Shitsuji", id: "main") {
            Root().environment(store).environment(pipe).environment(desk).environment(prefs).environment(projects)
                .preferredColorScheme(scheme)
                .frame(minWidth: 860, minHeight: 600)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(desk.recording ? L("Kaydı bitir", "Stop recording") : L("Yeni kayıt", "New recording")) { desk.toggle() }.keyboardShortcut("r")
                Button(L("Ses dosyası aç…", "Open audio file…")) { Intake.pick() }.keyboardShortcut("o")
                Divider()
                Button(L("Özeti olmayan \(pipe.unsummarized.count) kaydı özetle", "Summarise \(pipe.unsummarized.count) recordings without a summary")) { for r in pipe.unsummarized { pipe.enqueue(r.id) } }.disabled(pipe.unsummarized.isEmpty || prefs.mind == .off)
            }
        }
        Settings { SettingsView().environment(store).environment(prefs).environment(pipe).preferredColorScheme(scheme) }
        MenuBarExtra(isInserted: Binding(get: { prefs.menuBar }, set: { prefs.menuBar = $0 })) {
            Button(desk.recording ? L("Kaydı bitir", "Stop recording") : L("Kaydı başlat", "Start recording")) { desk.toggle() }
            if desk.recording { Button(desk.muted ? L("Mikrofonumu aç", "Unmute my microphone") : L("Mikrofonumu kapat", "Mute my microphone")) { desk.muted.toggle() } }
            Divider()
            OpenButton()
            Button(L("Çık", "Quit")) { NSApp.terminate(nil) }
        } label: {
            if desk.recording { Image(systemName: "record.circle.fill"); Text(clock(desk.elapsed)) } else { Image(systemName: "circle.grid.cross") }
        }
    }
    private var scheme: ColorScheme? { prefs.look == .light ? .light : prefs.look == .dark ? .dark : nil }
}

private struct OpenButton: View {
    @Environment(\.openWindow) private var open
    var body: some View { Button(L("Shitsuji'yi göster", "Show Shitsuji")) { open(id: "main"); NSApp.activate() } }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        Shot.runIfAsked()
        Pipeline.shared.recover()
        Projects.shared.refresh()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { _ = Desk.shared.finish() }      // bant kapanır, işlem sonraki açılışta sürer
        MainActor.assumeIsolated { Helper.stopAll() }
        return .terminateNow
    }
}

enum Route: Equatable { case shelf, cloth(UUID), project(String) }

struct Root: View {
    @Environment(Prefs.self) private var prefs
    @Environment(Desk.self) private var desk
    @State private var route: Route = Shot.route ?? .shelf
    @State private var from: Route = .shelf          // kayıttan geri dönünce projeye dönülür
    @Namespace private var space

    var body: some View {
        ZStack {
            Tone.wall.ignoresSafeArea()
            if desk.recording { LoomView { from = .shelf; route = .cloth($0) }.transition(.opacity) }
            else {
                switch route {
                case .shelf: ShelfView(open: { from = .shelf; route = .cloth($0) }, enter: { route = .project($0) }).transition(.opacity)
                case .cloth(let id): ClothView(id: id) { route = from }.id(id).transition(.opacity)
                case .project(let p): ProjectView(name: p, back: { route = .shelf }, open: { from = route; route = .cloth($0) }, moved: { route = .project($0) }).id(p).transition(.opacity)
                }
            }
        }
        .id(prefs.tongue)          // dil değişince bütün metinler yeniden yazılır
        .foregroundStyle(Tone.ink)
        .animation(.easeInOut(duration: 0.22), value: route)
        .animation(.easeInOut(duration: 0.3), value: desk.recording)
        .dropDestination(for: URL.self) { urls, _ in Intake.add(urls); return true }
        .alert(L("Kayıt başlatılamadı", "Couldn't start recording"), isPresented: Binding(get: { desk.problem != nil }, set: { if !$0 { desk.problem = nil } })) {
            Button(L("Ses izinlerini aç", "Open audio permissions")) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!) }
            Button(L("Tamam", "OK"), role: .cancel) {}
        } message: { Text(desk.problem ?? "") }
    }
}

/// Dışarıdan ses dosyası alma.
@MainActor enum Intake {
    static func pick() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.audio, .movie]; p.allowsMultipleSelection = true
        if p.runModal() == .OK { add(p.urls) }
    }
    static func add(_ urls: [URL]) {
        for u in urls {
            Task {
                let a = AVURLAsset(url: u)
                guard let d = try? await a.load(.duration).seconds, d > 1, (try? await a.loadTracks(withMediaType: .audio))?.isEmpty == false else { return }
                var r = Record(title: u.deletingPathExtension().lastPathComponent, named: true, date: (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date(), duration: d)
                r.imported = true
                let s = Store.shared; s.save(r)
                let to = s.file(r.id, "system.m4a")
                do {
                    try? FileManager.default.removeItem(at: to)
                    guard let e = AVAssetExportSession(asset: a, presetName: AVAssetExportPresetAppleM4A) else { throw Sound.Failure(L("Dosya okunamadı.", "Couldn't read the file.")) }
                    try await e.export(to: to, as: .m4a)
                    Pipeline.shared.enqueue(r.id)
                } catch { s.update(r.id) { $0.problem = L("Dosya açılamadı: \(error.localizedDescription)", "Couldn't open the file: \(error.localizedDescription)"); $0.stage = .failed } }
            }
        }
    }
}

/// Yalnızca DEV derlemesinde: SHITSUJI_SHOT=çıktı.png ile kendi penceresinin görüntüsünü yazar ve çıkar.
@MainActor enum Shot {
    #if DEV
    static let env = ProcessInfo.processInfo.environment
    static var route: Route? { env["SHITSUJI_PROJECT"].map { .project($0) } ?? env["SHITSUJI_ROUTE"].flatMap(UUID.init).map { .cloth($0) } }
    static var lit: [Int] { (env["SHITSUJI_LIT"] ?? "").split(separator: ",").compactMap { Int($0) } }
    static var query: String { env["SHITSUJI_QUERY"] ?? "" }
    static var tab: Int { Int(env["SHITSUJI_SETTINGS"] ?? "") ?? 0 }
    static func runIfAsked() {
        if let l = env["SHITSUJI_TONGUE"] { Prefs.shared.tongue = l }
        guard let out = env["SHITSUJI_SHOT"] else { return }
        if env["SHITSUJI_FRONT"] != nil { NSApp.activate() }
        for w in NSApp.windows { w.ignoresMouseEvents = true; w.setFrameOrigin(NSPoint(x: w.frame.minX, y: NSEvent.mouseLocation.y > 480 ? -760 : 420)) }      // imleç pencereye değmesin
        if let a = env["SHITSUJI_LOOK"] { NSApp.appearance = NSAppearance(named: a == "dark" ? .darkAqua : .aqua) }
        if env["SHITSUJI_RUN"] != nil, case .cloth(let id)? = route { Pipeline.shared.redo(id) }
        if env["SHITSUJI_REC"] != nil { Desk.shared.start() }
        Task {
            try? await Task.sleep(for: .seconds(Double(env["SHITSUJI_WAIT"] ?? "") ?? 2.5))
            if env["SHITSUJI_RUN"] == "wait" { while !Pipeline.shared.unwatched { try? await Task.sleep(for: .seconds(1)) }; try? await Task.sleep(for: .seconds(1)) }
            typealias Grab = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            if env["SHITSUJI_SETTINGS"] != nil {
                let m = NSApp.mainMenu?.items.first?.submenu, i = m?.items.firstIndex { $0.title.hasPrefix("Settings") || $0.title.hasPrefix("Ayarlar") }
                NSApp.activate(); if let m, let i { m.performActionForItem(at: i) } else { print("ayar menüsü yok", m?.items.map(\.title) ?? []) }; try? await Task.sleep(for: .seconds(1.5))
            }
            if let l = env["SHITSUJI_SWITCH"] { Prefs.shared.tongue = l; try? await Task.sleep(for: .seconds(1)) }
            guard let w = (env["SHITSUJI_SETTINGS"] != nil ? NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } : nil) ?? NSApp.windows.last(where: { $0.isVisible && $0.frame.width > 400 }), let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
                  let img = unsafeBitCast(f, to: Grab.self)(.null, 8, UInt32(w.windowNumber), 1)?.takeRetainedValue() else { print("pencere yok", NSApp.windows.map(\.frame)); exit(2) }
            do { try NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out)) } catch { print(error); exit(3) }
            if Desk.shared.recording { _ = Desk.shared.finish() }
            exit(0)
        }
    }
    #else
    static let route: Route? = nil, lit: [Int] = [], query = "", tab = 0
    static func runIfAsked() {}
    #endif
}
