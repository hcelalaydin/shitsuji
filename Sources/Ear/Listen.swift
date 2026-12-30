import Foundation
import Kit
import whisper

/// whisper.cpp sarmalayıcısı.
final class Listener {
    struct Chunk { var from: Int; var count: Int }        // örnek
    struct Heard { var words: [Word]; var score: Double; var language: String }

    private let ctx: OpaquePointer
    private let vad: OpaquePointer
    private let threads: Int32 = 6
    private let bpe: BPE
    let precise: Bool

    init(models: String, whisper name: String, precise: Bool = true) throws {
        whisper_log_set({ _, _, _ in }, nil)
        let precise = precise && ProcessInfo.processInfo.environment["FLASH"] == nil
        self.precise = precise
        var p = whisper_context_default_params()
        p.use_gpu = true
        p.flash_attn = !precise
        p.dtw_token_timestamps = precise
        p.dtw_aheads_preset = name.contains("turbo") ? WHISPER_AHEADS_LARGE_V3_TURBO : WHISPER_AHEADS_LARGE_V3
        // Kullanıcının kendi eklediği model başka bir klasörde durabilir ve başka boyda olabilir.
        let low = name.lowercased()
        for (k, a) in [("tiny", WHISPER_AHEADS_TINY), ("base", WHISPER_AHEADS_BASE), ("small", WHISPER_AHEADS_SMALL), ("medium", WHISPER_AHEADS_MEDIUM), ("large-v2", WHISPER_AHEADS_LARGE_V2)] where low.contains(k) { p.dtw_aheads_preset = a }
        if !["tiny", "base", "small", "medium", "large", "turbo"].contains(where: low.contains) { p.dtw_aheads_preset = WHISPER_AHEADS_N_TOP_MOST; p.dtw_n_top = 2 }
        guard let c = whisper_init_from_file_with_params(name.hasPrefix("/") ? name : models + "/" + name, p) else {
            throw Sound.Failure(L("Konuşma modeli açılamadı: \(name)", "Couldn't open the speech model: \(name)"))
        }
        guard let v = whisper_vad_init_from_file_with_params(models + "/ggml-silero-v6.2.0.bin", whisper_vad_default_context_params()) else {
            throw Sound.Failure(L("Ses algılama modeli açılamadı", "Couldn't open the voice detection model"))
        }
        ctx = c; vad = v
        bpe = BPE(vocabulary: (0..<whisper_token_eot(c)).map { i in
            whisper_token_to_str(c, i).map { p in Array(UnsafeBufferPointer(start: UnsafeRawPointer(p).assumingMemoryBound(to: UInt8.self), count: strlen(p))) } ?? []
        })
    }
    deinit { whisper_free(ctx); whisper_vad_free(vad) }

    // MARK: konuşma nerede?

    /// Konuşma aralıkları, saniye.
    func speech(_ s: Samples) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        let sr = Samples.rate, block = 300 * sr
        var p = 0
        while p < s.count {
            autoreleasepool {
                let x = s.read(p, min(block, s.count - p))
                var v = whisper_vad_default_params()
                v.threshold = 0.45; v.min_speech_duration_ms = 200; v.min_silence_duration_ms = 250; v.speech_pad_ms = 120
                if let seg = whisper_vad_segments_from_samples(vad, v, x, Int32(x.count)) {
                    let base = Double(p) / Double(sr)
                    for i in 0..<whisper_vad_segments_n_segments(seg) {      // birim: 10 ms
                        let a = Double(whisper_vad_segments_get_segment_t0(seg, i)) / 100
                        let b = Double(whisper_vad_segments_get_segment_t1(seg, i)) / 100
                        if b > a { out.append((base + a)...(base + b)) }
                    }
                    whisper_vad_free_segments(seg)
                }
            }
            p += block
        }
        return out
    }

    /// Konuşma aralıklarını sessizlikten bölünmüş ≤ 27 sn'lik parçalara toplar.
    static func chunks(_ speech: [ClosedRange<Double>]) -> [Chunk] {
        var out: [(Double, Double)] = []
        for r in speech {
            var a = r.lowerBound; let b = r.upperBound
            if let l = out.last, b - l.0 <= 27, a - l.1 < 3 { out[out.count - 1].1 = b; continue }
            while b - a > 28 { out.append((a, a + 27)); a += 27 }
            out.append((a, b))
        }
        return out.map { Chunk(from: Int($0.0 * 16_000), count: Int(($0.1 - $0.0) * 16_000)) }
    }

    // MARK: dil

    /// En uzun birkaç parçadan dil oylaması.
    func language(_ s: Samples, _ chunks: [Chunk], among: [String]? = nil) -> [String: Double] {
        var votes: [String: Double] = [:]
        let n = Int(whisper_lang_max_id()) + 1
        for c in chunks.sorted(by: { $0.count > $1.count }).prefix(3) {
            let x = s.read(c.from, c.count)
            guard whisper_pcm_to_mel(ctx, x, Int32(x.count), threads) == 0 else { continue }
            var pr = [Float](repeating: 0, count: n)
            guard whisper_lang_auto_detect(ctx, 0, threads, &pr) >= 0 else { continue }
            for i in 0..<n where pr[i] > 0.02 { votes[String(cString: whisper_lang_str(Int32(i))), default: 0] += Double(pr[i]) }
        }
        return votes
    }

    // MARK: dinle

    func hear(_ s: Samples, _ c: Chunk, language: String, prompt: String) -> Heard {
        let x = s.read(c.from, c.count + 1600)
        let base = Double(c.from) / 16_000, limit = Double(c.count) / 16_000 + 0.1
        let beam = ProcessInfo.processInfo.environment["BEAM"].flatMap(Int32.init) ?? 5
        var p = whisper_full_default_params(beam > 1 ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY)
        p.beam_search.beam_size = beam; p.greedy.best_of = 1
        p.n_threads = threads
        p.print_progress = false; p.print_realtime = false; p.print_timestamps = false; p.print_special = false
        p.no_context = true
        p.token_timestamps = true
        p.suppress_nst = true
        p.temperature_inc = 0.2
        p.entropy_thold = 2.4; p.logprob_thold = -1.0; p.no_speech_thold = 0.6
        let hint = prompt.isEmpty ? [] : tokens(" " + prompt).suffix(200) + []
        let rc = language.withCString { l in hint.withUnsafeBufferPointer { q in
            p.language = l
            p.prompt_tokens = q.baseAddress; p.prompt_n_tokens = Int32(q.count)
            return whisper_full(ctx, p, x, Int32(x.count))
        } }
        guard rc == 0 else { return Heard(words: [], score: -9, language: language) }

        var words: [Word] = [], sum = 0.0, count = 0
        let eot = whisper_token_eot(ctx)
        for i in 0..<whisper_full_n_segments(ctx) {
            if whisper_full_get_segment_no_speech_prob(ctx, i) > 0.85 { continue }
            var bytes: [UInt8] = [], ps: [Float] = [], t0 = 0.0, t1 = 0.0
            func flush() {
                guard !bytes.isEmpty else { return }
                let t = String(decoding: bytes, as: UTF8.self)
                if !t.trimmingCharacters(in: .whitespaces).isEmpty {
                    words.append(Word(t: t, s: base + min(t0, limit), e: base + min(max(t1, t0 + 0.05), limit), p: ps.min() ?? 0))
                }
                bytes = []; ps = []
            }
            for j in 0..<whisper_full_n_tokens(ctx, i) {
                let d = whisper_full_get_token_data(ctx, i, j)
                guard d.id < eot, let c = whisper_full_get_token_text(ctx, i, j) else { continue }
                let raw = Array(UnsafeBufferPointer(start: UnsafeRawPointer(c).assumingMemoryBound(to: UInt8.self), count: strlen(c)))
                guard !raw.isEmpty else { continue }
                let at = precise && d.t_dtw >= 0 ? Double(d.t_dtw) / 100 : Double(d.t0) / 100
                if raw[0] == 32 { flush() }
                if bytes.isEmpty { t0 = at }
                t1 = precise && d.t_dtw >= 0 ? at + 0.12 : Double(d.t1) / 100
                bytes += raw; ps.append(d.p)
                sum += Double(d.plog); count += 1
            }
            flush()
        }
        // DTW yalnızca başlangıç anını verir; bitiş, sonraki kelimenin başlangıcını aşamaz.
        for i in words.indices.dropLast() {
            if words[i + 1].s < words[i].s { words[i + 1].s = words[i].s }
            words[i].e = min(max(words[i].e, min(words[i + 1].s, words[i].s + 0.6)), max(words[i + 1].s, words[i].s + 0.02))
        }
        return Heard(words: words, score: count == 0 ? -9 : sum / Double(count), language: language)
    }

    func tokens(_ s: String) -> [whisper_token] { bpe.encode(s) }

    // MARK: sesi hakem yap

    /// log P(metin | ses, ipucu) — adaylar aynı sese karşı puanlanır.
    func scores(_ s: Samples, from: Double, to: Double, language: String, prompt: String, candidates: [String]) -> [Double] {
        let a = Int(max(0, from) * 16_000), x = s.read(a, min(Int((to - from) * 16_000), 29 * 16_000))
        guard whisper_pcm_to_mel(ctx, x, Int32(x.count), threads) == 0, whisper_encode(ctx, 0, threads) == 0 else {
            return candidates.map { _ in -.infinity }
        }
        var head: [whisper_token] = []
        if !prompt.isEmpty { head = [whisper_token_prev(ctx)] + tokens(" " + prompt).suffix(200) }
        head += [whisper_token_sot(ctx), whisper_token_lang(ctx, whisper_lang_id(language)), whisper_token_transcribe(ctx), whisper_token_not(ctx)]
        let vocab = Int(whisper_n_vocab(ctx))
        return candidates.map { text in
            let body = tokens(" " + text.trimmingCharacters(in: .whitespaces)) + [whisper_token_eot(ctx)]
            guard whisper_decode(ctx, head, Int32(head.count), 0, threads) == 0 else { return -.infinity }
            var past = Int32(head.count), total = 0.0, row = head.count - 1      // her belirtecin kendi satırı var; ipucunun sonuncusu gerek
            for tok in body {
                let l = UnsafeBufferPointer(start: whisper_get_logits(ctx) + row * vocab, count: vocab); row = 0
                let m = l.max() ?? 0
                var z = 0.0; for v in l { z += exp(Double(v - m)) }
                total += Double(l[Int(tok)] - m) - log(z)
                var one = tok
                if whisper_decode(ctx, &one, 1, past, threads) != 0 { return -.infinity }
                past += 1
            }
            return total
        }
    }
}
