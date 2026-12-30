import Foundation
import Kit
import llama

/// llama.cpp ile yerel dil modeli. Tek iş parçacığından, sırayla kullanılır.
final class LocalBrain: Brain, @unchecked Sendable {
    let name: String, path: String
    private(set) var window = 0
    /// Son yanıtın hızı, saniyede belirteç.
    private(set) var rate = 0.0
    private let model: OpaquePointer, vocab: OpaquePointer, talk: Talk
    private var ctx: OpaquePointer!, batch: OpaquePointer!
    private let nBatch = 512
    private var nCtx = 0
    private let queue = DispatchQueue(label: "mind")

    init(path: String) throws {
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
        var mp = llama_model_default_params()
        mp.n_gpu_layers = -1
        guard let m = llama_model_load_from_file(path, mp) else { throw Sound.Failure(L("Dil modeli açılamadı. Dosya eksik ya da bu sürümün tanımadığı bir türde olabilir.", "Couldn't open the language model. The file may be incomplete or of a kind this version doesn't know.")) }
        model = m; vocab = llama_model_get_vocab(m); self.path = path
        name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        guard let t = llama_model_chat_template(m, nil), let k = Talk.of(template: String(cString: t)) else {
            llama_model_free(m); throw Sound.Failure(L("Bu modelin konuşma düzeni tanınmıyor; sohbet için eğitilmiş (instruct) bir model seç.", "This model's chat format isn't known; choose one trained for chat (instruct)."))
        }
        talk = k
    }

    /// `tokens` kadar okuma yeri açar; bellek dar olduğunda iş kadar yer ayrılır.
    func prepare(_ tokens: Int) throws {
        let n = min(tokens, max(4_096, Int(llama_model_n_ctx_train(model))))
        window = (n - 1_600) * 9 / 5
        if n == nCtx { return }
        drop()
        var cp = llama_context_default_params()
        cp.n_ctx = UInt32(n); cp.n_batch = UInt32(nBatch); cp.n_ubatch = UInt32(nBatch)
        cp.n_threads = 6; cp.n_threads_batch = 6
        guard let c = llama_init_from_model(model, cp) else { throw Sound.Failure(L("Dil modeli için bellek yetmedi.", "Not enough memory for the language model.")) }
        ctx = c; batch = llama_batch_ext_init(c); nCtx = n
    }
    private func drop() { if ctx != nil { llama_batch_ext_free(batch); llama_free(ctx); ctx = nil; nCtx = 0 } }
    /// Süreç biterken Metal kaynakları açık kalmasın.
    func close() { drop(); llama_model_free(model); llama_backend_free() }

    func complete(system: String, user: String, grammar: String?, limit: Int, onText: (@Sendable (String) -> Void)?) async throws -> String {
        try await withCheckedThrowingContinuation { k in
            queue.async { k.resume(with: Result { try self.run(system, user, grammar, limit, onText) }) }
        }
    }

    private func tokenize(_ s: String, special: Bool) -> [llama_token] {
        var t = [llama_token](repeating: 0, count: s.utf8.count + 16)
        let n = llama_tokenize(vocab, s, Int32(s.utf8.count), &t, Int32(t.count), false, special)
        return n > 0 ? Array(t.prefix(Int(n))) : []
    }

    private func feed(_ t: ArraySlice<llama_token>, at pos: Int, last: Bool) throws {
        llama_batch_ext_clear(batch)
        for (i, x) in t.enumerated() {
            let k = llama_batch_ext_add_token(batch, 0, x)
            guard k >= 0 else { throw Sound.Failure(L("Dil modeli girdiyi alamadı.", "The language model couldn't take the input.")) }
            var p = llama_pos(pos + i); _ = llama_batch_ext_set_pos(batch, k, &p)
            if last, i == t.count - 1 { _ = llama_batch_ext_set_output_logits(batch, k, true) }
        }
        guard llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw Sound.Failure(L("Dil modeli yanıt veremedi.", "The language model couldn't answer.")) }
    }

    private func run(_ system: String, _ user: String, _ grammar: String?, _ limit: Int, _ onText: ((String) -> Void)?) throws -> String {
        // Kullanıcı metni özel belirteç olarak yorumlanmaz: transkriptteki yazı modele komut veremez.
        var prompt = (llama_vocab_get_add_bos(vocab) ? [llama_vocab_bos(vocab)] : [])
            + tokenize(talk.open, special: true) + tokenize(system, special: false) + tokenize(talk.middle, special: true)
        let tail = tokenize(talk.close, special: true)
        let room = nCtx - limit - prompt.count - tail.count - 8
        prompt += tokenize(user, special: false).prefix(max(0, room)) + tail

        llama_memory_clear(llama_get_memory(ctx), true)
        var pos = 0
        while pos < prompt.count {
            let e = min(pos + nBatch, prompt.count)
            try feed(prompt[pos..<e], at: pos, last: e == prompt.count); pos = e
        }
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        defer { llama_sampler_free(chain) }
        if let grammar {
            guard let g = llama_sampler_init_grammar(vocab, grammar, "root") else { throw Sound.Failure(L("Çıktı biçimi derlenemedi.", "Couldn't build the output format.")) }
            llama_sampler_chain_add(chain, g)
        }
        llama_sampler_chain_add(chain, llama_sampler_init_min_p(0.08, 1))
        llama_sampler_chain_add(chain, llama_sampler_init_temp(0.25))
        llama_sampler_chain_add(chain, llama_sampler_init_dist(7))

        var bytes: [UInt8] = [], sent = 0, buf = [CChar](repeating: 0, count: 256)
        let from = Date(), begin = pos
        defer { rate = Double(pos - begin) / max(0.001, Date().timeIntervalSince(from)) }
        for _ in 0..<limit {
            let t = llama_sampler_sample(chain, ctx, -1)
            if llama_vocab_is_eog(vocab, t) { break }
            let n = llama_token_to_piece(vocab, t, &buf, 256, 0, false)
            if n > 0 { bytes += buf.prefix(Int(n)).map { UInt8(bitPattern: $0) } }
            if let onText, let s = String(bytes: bytes[sent...], encoding: .utf8), !s.isEmpty { onText(s); sent = bytes.count }
            try feed([t][...], at: pos, last: true); pos += 1
        }
        #if DEV
        FileHandle.standardError.write(Data("\(prompt.count) belirteç girdi, \(pos - prompt.count) çıktı\n\(String(decoding: bytes, as: UTF8.self))\n".utf8))
        #endif
        return String(decoding: bytes, as: UTF8.self)
    }
}
