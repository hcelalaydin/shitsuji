import FluidAudio
import Foundation
import Kit

// Kullanım: Ear <iş.json>   → ilerleme stdout'a JSON satırları, sonuç <work>/result.json
setvbuf(stdout, nil, _IOLBF, 0)
do {
    guard CommandLine.arguments.count > 1 else { throw Sound.Failure(L("iş dosyası verilmedi", "no job file given")) }
    let job = try JSONDecoder().decode(EarJob.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
    let work = URL(fileURLWithPath: job.work)
    switch job.mode {
    case .clean:
        let r = try await Clean.run(job)
        try JSONEncoder().encode(r.track).write(to: work.appending(path: "track.json"))
        try Clean.render(job, r, to: work.appending(path: "play.m4a"))
        try Clean.pair(r, to: work.appending(path: "pair.m4a"))
    case .prepare:
        try await Who.prepare()
    case .transcribe:
        let o = try await Transcribe.run(job)
        try JSONEncoder().encode(o).write(to: work.appending(path: "result.json"))
    case .verify:
        let o = try JSONDecoder().decode(Transcribe.Output.self, from: Data(contentsOf: work.appending(path: "result.json")))
        try JSONEncoder().encode(try Verify.run(job, o.transcript)).write(to: work.appending(path: "verified.json"))
    }
    Signal(done: true).emit()
} catch {
    Signal(error: error.localizedDescription).emit()
    exit(1)
}
