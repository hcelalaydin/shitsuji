import Foundation

/// Bir dil modelinin beklediği konuşma düzeni. Sohbet şablonları tam bir programlama dili (Jinja) ister;
/// burada yalnızca sistem + kullanıcı + yanıt gerektiğinden aileyi tanımak yeter.
public struct Talk: Equatable, Sendable {
    /// Sistem metninden önce, iki metnin arasında ve kullanıcı metninden sonra gelen özel yazılar.
    public var open: String, middle: String, close: String

    public static let plain = Talk(open: "<|im_start|>system\n", middle: "<|im_end|>\n<|im_start|>user\n", close: "<|im_end|>\n<|im_start|>assistant\n")

    /// Tanınmayan şablonda nil: yanlış düzenle konuşturulan model saçmalar, bunu baştan söylemek daha iyi.
    public static func of(template t: String) -> Talk? {
        if t.contains("<|im_start|>") {
            var k = plain
            // Düşünme kapatılır: özet biçimi zaten dilbilgisiyle sınırlı, düşünce metni oraya sığmaz.
            if t.contains("Reasoning effort is set to") {
                k.open = "<|im_start|>system\nReasoning effort is set to off.<|im_end|>\n" + k.open; k.close += "<think></think>"
            } else if t.contains("<think>") { k.close += "<think>\n\n</think>\n\n" }
            return k
        }
        if t.contains("<|turn>") { return Talk(open: "<|turn>system\n", middle: "<turn|>\n<|turn>user\n", close: "<turn|>\n<|turn>model\n<|channel>thought\n<channel|>") }
        if t.contains("<start_of_turn>") { return Talk(open: "<start_of_turn>user\n", middle: "\n\n", close: "<end_of_turn>\n<start_of_turn>model\n") }
        if t.contains("<|start_header_id|>") {
            func h(_ r: String) -> String { "<|start_header_id|>\(r)<|end_header_id|>\n\n" }
            return Talk(open: h("system"), middle: "<|eot_id|>" + h("user"), close: "<|eot_id|>" + h("assistant"))
        }
        if t.contains("[SYSTEM_PROMPT]") { return Talk(open: "[SYSTEM_PROMPT]", middle: "[/SYSTEM_PROMPT][INST]", close: "[/INST]") }
        if t.contains("[INST]") { return Talk(open: "[INST] ", middle: "\n\n", close: " [/INST]") }
        if t.contains("<|channel|>"), t.contains("<|message|>") {
            return Talk(open: "<|start|>system<|message|>Reasoning: low\n\n# Valid channels: analysis, commentary, final.<|end|><|start|>developer<|message|># Instructions\n\n",
                        middle: "<|end|><|start|>user<|message|>", close: "<|end|><|start|>assistant<|channel|>final<|message|>")
        }
        return nil
    }
}
