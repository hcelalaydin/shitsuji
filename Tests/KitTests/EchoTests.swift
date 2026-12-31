import XCTest
@testable import Kit

final class EchoTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "kit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    // MARK: metin

    func testBPESplitsLikeGPT2() {
        XCTAssertEqual(BPE.pieces("Kök boya, 42'ye çıktı."), ["Kök", " boya", ",", " 42", "'", "ye", " çıktı", "."])
    }
    func testBPEMergesByRankAndKeepsTurkishBytes() {
        // ş iki bayttır; sıra: tek baytlar, sonra "ş", sonra "aş".
        let v: [[UInt8]] = (0..<256).map { [UInt8($0)] } + [Array("ş".utf8), Array("aş".utf8)]
        XCTAssertEqual(BPE(vocabulary: v).encode("taş"), [Int32(UInt8(ascii: "t")), 257])
    }
    func testSounding() {
        XCTAssertLessThanOrEqual(Sounding.distance("KERAPİ", "Kerafi"), 0.25)
        XCTAssertLessThanOrEqual(Sounding.distance("Ke rafis", "Kerafi"), 0.25)
        XCTAssertTrue(Sounding.near("telefoniya", "Telephonia"))
        XCTAssertFalse(Sounding.near("tamam", "bisiklet"))
    }
    private func say(_ s: String, id: Int = 1, p: Float = 0.9, at: Double = 0) -> Utterance {
        Utterance(id: id, speaker: "me", channel: .mic, words: s.split(separator: " ").enumerated().map { Word(t: " " + $1, s: at + Double($0), e: at + Double($0) + 0.8, p: p) })
    }
    private func talk(_ u: [Utterance]) -> Transcript { Transcript(language: "tr", engine: "", speakers: [Person(id: "me", name: "Ben")], utterances: u) }

    func testKnownTermIsRecognisedInMangledForms() {
        let t = talk([say("Dün KERAPİ'nin kapısı açıktı"), say("yarın Ke rafis yolunu soralım", id: 2), say("Kerafi tamam", id: 3)])
        let d = Thinker.echoes(of: ["Kerafi"], in: t)
        XCTAssertTrue(d.contains { $0.utterance == 1 && $0.heard == "KERAPİ'nin" && $0.proposed == "Kerafi'nin" })
        XCTAssertTrue(d.contains { $0.utterance == 2 && $0.heard == "Ke rafis" && $0.proposed == "Kerafi" })
        XCTAssertFalse(d.contains { $0.utterance == 3 })
    }
    func testChangesFindsOnlyReplacedWords() {
        let c = Thinker.changes(["Mars", "diye", "bir", "gezegen", "var."], ["Marş", "diye", "bir", "gezegen", "var"])
        XCTAssertEqual(c.map(\.0), ["Mars"]); XCTAssertEqual(c.map(\.1), ["Marş"])
    }
    func testSpotsPickUncertainWordsWithContext() {
        var u = say("bir iki üç dört beş altı yedi sekiz dokuz on onbir oniki"); u.words[5].p = 0.1
        let s = Thinker.spots([u][...], most: 5)
        XCTAssertEqual(s.count, 1); XCTAssertTrue(s[0].range.contains(5))
    }
    func testLongLineIsSplitIntoSentencesWithoutLoss() {
        let s = Array(repeating: "Bütçe kırk iki bin lira olarak onaylandı.", count: 6).joined(separator: " ")
        let x = Thinker.sentences(s)
        XCTAssertGreaterThan(x.count, 1); XCTAssertEqual(x.joined(separator: " "), s)
        XCTAssertEqual(Thinker.sentences("Kısa. Söz."), ["Kısa. Söz."])
    }

    // MARK: özet (sahte model)

    private struct Fake: Brain {
        let name = "fake", window = 100_000; let replies: @Sendable (String) -> String
        func complete(system: String, user: String, grammar: String?, limit: Int, onText: (@Sendable (String) -> Void)?) async throws -> String { replies(system) }
    }
    func testSummaryDropsInventedEvidenceDatesAndPeople() async throws {
        let b = Fake { sys in
            if sys.hasPrefix("Write the headline") { return #"{"title":", Kamp","gist":"Çadır cuma gelecek."}"# }
            return #"{"items":[{"kind":"decision","text":"Uydurma","ev":[99]},{"kind":"action","text":"Çadırı getir","owner":"Defne","due":"2023-10-27","ev":[1]},{"kind":"action","text":"Ara","owner":"Bora","due":"cuma","ev":[1]}],"topics":[{"title":"Kamp","gist":"x","from":1}],"open":[]}"#
        }
        let s = try await Thinker(b).summarize(talk([say("Defne çadırı cuma getirecek")]), notes: nil) { _ in }
        XCTAssertEqual(s.title, "Kamp"); XCTAssertTrue(s.decisions.isEmpty)
        XCTAssertEqual(s.actions[0].owner, "Defne"); XCTAssertNil(s.actions[0].due)
        XCTAssertNil(s.actions[1].owner); XCTAssertEqual(s.actions[1].due, "cuma")
    }

    func testLineNumbersMapBackToUtterances() {
        let long = Array(repeating: "Bütçe kırk iki bin lira olarak onaylandı.", count: 6).joined(separator: " ")
        let (parts, source) = Thinker.numbered(talk([say(long, id: 7), say("Tamam", id: 9)]), size: 10_000)
        XCTAssertEqual(parts.count, 1); XCTAssertGreaterThan(source.count, 2)
        XCTAssertEqual(source[1], 7); XCTAssertEqual(source[source.count], 9)
        XCTAssertTrue(parts[0].hasSuffix("#\(source.count) Ben: Tamam\n"))
    }

    // MARK: ses

    /// Konuşmaya benzer, tekrarlanabilir gürültü: hecelerle açılıp kapanır.
    private func voice(_ n: Int, seed: UInt64) -> [Float] {
        var s = seed, lp: Float = 0
        return (0..<n).map { i in
            s = s &* 6364136223846793005 &+ 1442695040888963407
            let r = Float(Int32(truncatingIfNeeded: s >> 32)) / Float(Int32.max)
            lp += 0.35 * (r - lp)
            let t = Double(i) / 16_000, on = sin(t * 2 * .pi * 2.7 + Double(seed)) > -0.2 ? 1.0 : 0.05
            return lp * 0.4 * Float(on)
        }
    }
    private func file(_ x: [Float], _ name: String) throws -> Samples {
        let u = dir.appending(path: name), w = try SampleWriter(u); try w.write(x); w.close(); return try Samples(url: u)
    }
    /// Gecikmesi kayıt ortasında sıçrayan yankı.
    func testDelayTrackerFollowsAJump() throws {
        let sr = 16_000, n = 80 * sr, far = voice(n, seed: 11)
        var mic = [Float](repeating: 0, count: n)
        for i in 0..<n { let d = i < n / 2 ? 3_200 : 4_480; if i >= d { mic[i] = far[i - d] * 0.3 } }      // 200 → 280 ms
        let t = DelayTracker().track(mic: try file(mic, "m"), system: try file(far, "s"))
        XCTAssertEqual(t.delay(at: 15), 0.200, accuracy: 0.006)
        XCTAssertEqual(t.delay(at: 65), 0.280, accuracy: 0.006)
    }

    /// Blokların birleştiği yerde ses ne tıklamalı ne de kısılmalı.
    func testBlocksJoinWithoutClicksOrFades() throws {
        let one = [Float](repeating: 0.5, count: 5_000)
        var tail: [Float]?
        let joined = (0..<3).flatMap { _ in Canceller.join(one, after: &tail, fade: 2_048) }
        XCTAssertEqual(joined.count, 3 * (5_000 - 2_048))
        for x in joined { XCTAssertEqual(x, 0.5, accuracy: 1e-5) }
        // Yankısız uzun kayıt: çıkan ses girenle aynı olmalı, ilk örnekten son bloğa kadar.
        let sr = 16_000, n = 40 * sr, x = (0..<n).map { Float(sin(2 * .pi * 440 * Double($0) / Double(sr)) * 0.3) }, out = dir.appending(path: "j")
        try Canceller.run(mic: file(x, "jm"), reference: file([Float](repeating: 0, count: n), "js"), cuts: [], to: out, linearOnly: true) { _ in }
        let y = try Samples(url: out).read(0, n)
        XCTAssertLessThan(zip(x, y).dropLast(sr).map { abs($0 - $1) }.max()!, 0.01)
    }

    func testOtherLanguageFollowsTheVotes() {
        XCTAssertEqual(Lang.other(than: "tr", votes: ["tr": 2, "az": 0.4]), "en")
        XCTAssertEqual(Lang.other(than: "de", votes: ["de": 2]), "en")
        XCTAssertEqual(Lang.other(than: "en", votes: ["en": 2, "cy": 0.03]), "tr")
        XCTAssertEqual(Lang.other(than: "en", votes: ["en": 2, "de": 0.6]), "de")
    }

    /// Yankı düşmeli, aynı anda konuşan kişinin sesi kalmalı.
    func testCancellerRemovesEchoAndKeepsTheVoice() throws {
        let sr = 16_000, n = 30 * sr, far = voice(n, seed: 11)
        var near = voice(n, seed: 77), echo = [Float](repeating: 0, count: n)
        for i in 0..<n {
            if i < 18 * sr || i > 26 * sr { near[i] = 0 }           // önce yalnız yankı, sonra ikisi birden
            for (d, g) in [(20, Float(0.5)), (180, 0.25), (900, 0.12)] where i >= d { echo[i] += far[i - d] * g }
        }
        let out = dir.appending(path: "c")
        try Canceller.run(mic: file(zip(near, echo).map(+), "m"), reference: file(far, "s"), cuts: [], to: out) { _ in }
        let y = try Samples(url: out)
        let left = Sound.dB(Sound.rms(y.read(5 * sr, 10 * sr))) - Sound.dB(Sound.rms(Array(echo[(5 * sr)..<(15 * sr)])))
        XCTAssertLessThan(left, -15)
        let a = y.read(19 * sr, 6 * sr), b = Array(near[(19 * sr)..<(25 * sr)])
        var ab: Float = 0, aa: Float = 0, bb: Float = 0
        for i in a.indices { ab += a[i] * b[i]; aa += a[i] * a[i]; bb += b[i] * b[i] }
        XCTAssertGreaterThan(ab / (aa * bb).squareRoot(), 0.85)
    }

    /// Uygulama ölse de bant okunur: başlıkta uzunluk "bilinmiyor" yazar.
    func testTapeSurvivesBeingCutMidWrite() throws {
        let u = dir.appending(path: "t.caf"), t = try Tape(url: u), x = [Float](repeating: 0.25, count: 48_000)
        for _ in 0..<10 { try x.withUnsafeBufferPointer { try t.write(mic: $0.baseAddress!, system: $0.baseAddress!, count: 48_000) } }
        let h = try FileHandle(forWritingTo: u); try h.truncate(atOffset: try h.seekToEnd() - 1_001); try h.close()      // kapatılmadan, yarım kare
        XCTAssertEqual(Tape.seconds(u), 10, accuracy: 0.05)
        let m = dir.appending(path: "a.m4a"); try Tape.compress(u, to: m)
        let raw = dir.appending(path: "mic"); try Sound.decode(m, channel: 0, to: raw)
        let s = try Samples(url: raw); XCTAssertEqual(Double(s.count) / 16_000, 10, accuracy: 0.15)
        XCTAssertEqual(Sound.rms(s.read(32_000, 64_000)), 0.25, accuracy: 0.02)
    }
}
