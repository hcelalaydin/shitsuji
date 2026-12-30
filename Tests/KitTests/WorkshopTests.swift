import Foundation
import Testing
@testable import Kit

@Suite struct Workshop {
    /// Beklenen metinler, modellerin kendi Jinja şablonlarının ürettiğiyle birebir karşılaştırılarak yazıldı.
    @Test func speaksEachFamily() {
        func say(_ t: String) -> String? { Talk.of(template: t).map { $0.open + "SYS" + $0.middle + "USR" + $0.close } }
        #expect(say("<|im_start|> … <think>") == "<|im_start|>system\nSYS<|im_end|>\n<|im_start|>user\nUSR<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n")
        #expect(say("<|im_start|> Reasoning effort is set to <think>") == "<|im_start|>system\nReasoning effort is set to off.<|im_end|>\n<|im_start|>system\nSYS<|im_end|>\n<|im_start|>user\nUSR<|im_end|>\n<|im_start|>assistant\n<think></think>")
        #expect(say("<|turn>") == "<|turn>system\nSYS<turn|>\n<|turn>user\nUSR<turn|>\n<|turn>model\n<|channel>thought\n<channel|>")
        #expect(say("<start_of_turn>") == "<start_of_turn>user\nSYS\n\nUSR<end_of_turn>\n<start_of_turn>model\n")
        #expect(say("[SYSTEM_PROMPT] [INST]") == "[SYSTEM_PROMPT]SYS[/SYSTEM_PROMPT][INST]USR[/INST]")
        #expect(say("bilinmeyen") == nil)
    }

    @Test func readsHubAddresses() {
        #expect(Hub.parse("unsloth/Qwen3.5-4B-GGUF")! == ("unsloth/Qwen3.5-4B-GGUF", nil))
        #expect(Hub.parse(" https://huggingface.co/a/b/blob/main/Q4/x-00001-of-00002.gguf?download=true ")! == ("a/b", "Q4/x-00001-of-00002.gguf"))
        #expect(Hub.parse("https://hf.co/a/b/tree/main")! == ("a/b", nil))
        #expect(Hub.parse("https://example.com/a/b") == nil); #expect(Hub.parse("merhaba") == nil); #expect(Hub.parse("../../etc") == nil)
        #expect(Hub.link("a/b", "Q4/x y.gguf").absoluteString == "https://huggingface.co/a/b/resolve/main/Q4/x%20y.gguf")
    }

    @Test func groupsShardsAndSkipsHelpers() {
        let v = Hub.variants([("Q8/m-Q8-00002-of-00002.gguf", 5), ("Q8/m-Q8-00001-of-00002.gguf", 7), ("m-Q4.gguf", 3), ("mmproj-F16.gguf", 1), ("MTP/mtp-m.gguf", 1), ("README.md", 1)])
        #expect(v.map(\.name) == ["m-Q4", "m-Q8"]); #expect(v[1].files == ["Q8/m-Q8-00001-of-00002.gguf", "Q8/m-Q8-00002-of-00002.gguf"]); #expect(v[1].bytes == 12)
    }

    @Test func knowsWhatFits() {
        let gb: UInt64 = 1 << 30
        #expect(Hub.fits(5_680_522_464, memory: 18 * gb)); #expect(!Hub.fits(16_817_244_384, memory: 18 * gb)); #expect(Hub.fits(16_817_244_384, memory: 32 * gb))
        #expect(!Hub.fits(5_680_522_464, memory: 8 * gb)); #expect(Hub.fits(2_740_937_888, memory: 8 * gb))
    }

    @Test func guessesOnlyWhenClear() {
        func t(_ s: String) -> Sorter.Bag { Sorter.bag(Transcript(language: "tr", engine: "", speakers: [], utterances: [Utterance(id: 1, speaker: "a", channel: .mic, words: s.split(separator: " ").map { Word(t: " " + $0, s: 0, e: 1, p: 1) })])) }
        let cook = "tencere tavada fırında hamuru mayası tuzluk biberiye soğanlar sarımsak zeytinyağı tereyağı unlar şekerli sütlaç peynirli yoğurtlu pilavın çorbası soslar baharat kekikli naneli limonata bıçaklar tahtası kaşıklar tabaklar mercimek nohutlu fasulye patlıcan domatesli"
        let sail = "yelkenli rüzgarı dümenci limanda tekneler halatlar demirle dalgalar pusula haritası kaptanlar güverte direkler fırtınalı koyunda adalar iskele mürettebat rotası yosunlu denizde martılar fenerli akıntılar şamandıra yelekler kürekler pervane sintine kamarada"
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
        let all = [a: t(cook), b: t(sail), c: t(cook + " toplantı"), d: t(sail + " takvim"), e: t("merhaba nasılsın görüşürüz")]
        #expect(Sorter.guess(all, known: [a: "Yemek", b: "Yelken"]) == [c: "Yemek", d: "Yelken"])
        #expect(Sorter.guess(all, known: [:]).isEmpty)
    }
}
