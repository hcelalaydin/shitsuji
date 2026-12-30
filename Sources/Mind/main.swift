import Foundation
import Kit

// Kullanım: Mind <iş.json> <sonuç.json>   tek iş, sonra çıkar
//           Mind serve                    stdin'den satır satır {"job":…,"out":…} okur; model işler arasında bellekte kalır
struct Order: Decodable { var job: String; var out: String }

nonisolated(unsafe) var brain: LocalBrain?

func work(_ o: Order) async throws {
    let job = try JSONDecoder().decode(MindJob.self, from: Data(contentsOf: URL(fileURLWithPath: o.job)))
    let out = URL(fileURLWithPath: o.out)
    if brain?.path != job.model {
        brain?.close(); brain = nil
        Signal(stage: "load", progress: 0).emit()
        brain = try LocalBrain(path: job.model)
    }
    let b = brain!, least = job.mode == .ask ? 14_336 : 10_240
    try b.prepare(job.mode == .probe ? 4_096 : max(least, job.context ?? 0))
    var thinker = Thinker(b, outputLanguage: job.outputLanguage)
    if let c = job.context, c > least { thinker.reach = b.window }
    switch job.mode {
    case .refine:
        let d = try await thinker.doubts(job.transcript, glossary: job.glossary) { Signal(stage: "refine", progress: $0).emit() }
        try JSONEncoder().encode(d).write(to: out)
    case .summarize:
        let s = try await thinker.summarize(job.transcript, notes: job.notes) { Signal(stage: "summarize", progress: $0).emit() }
        try JSONEncoder().encode(s).write(to: out)
    case .ask:
        let a = try await thinker.answer(job.question ?? "", job.transcript) { Signal(text: $0).emit() }
        try Data(a.utf8).write(to: out)
    case .probe:
        let a = try await b.complete(system: L("Kısa ve düzgün Türkçe yaz.", "Write short, correct English."), user: L("Kilim nedir? Tek cümleyle anlat.", "What is a kilim? Answer in one sentence."), grammar: nil, limit: 90, onText: nil)
        try JSONEncoder().encode(Probe(text: a.trimmingCharacters(in: .whitespacesAndNewlines), rate: b.rate)).write(to: out)
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
if args.dropFirst().first == "serve" {
    // Uygulama kapanır ya da çökerse stdin biter, süreç de biter; arkada model kalmaz.
    while let line = readLine() {
        guard let o = try? JSONDecoder().decode(Order.self, from: Data(line.utf8)) else { continue }
        do { try await work(o); Signal(done: true).emit() } catch { Signal(error: error.localizedDescription).emit() }
    }
    brain?.close()
} else {
    do {
        guard args.count > 2 else { throw Sound.Failure(L("iş dosyası verilmedi", "no job file given")) }
        try await work(Order(job: args[1], out: args[2])); brain?.close()
        Signal(done: true).emit()
    } catch { Signal(error: error.localizedDescription).emit(); exit(1) }
}
