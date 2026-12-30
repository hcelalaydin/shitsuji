import Foundation

/// Arayüz dili. Metinler iki dilde yan yana yazılır: `L("Kaydet", "Record")`.
/// Kaynak paketi kullanılmaz; yardımcı süreçler dili ortam değişkeninden alır.
public enum Lang {
    public static let key = "SHITSUJI_LANG"
    nonisolated(unsafe) public static var turkish = ProcessInfo.processInfo.environment[key] == "tr"
    public static var locale: Locale { Locale(identifier: turkish ? "tr_TR" : "en_GB") }
    /// Alt süreçlere geçen ortam.
    public static var environment: [String: String] { ProcessInfo.processInfo.environment.merging([key: turkish ? "tr" : "en"]) { $1 } }
}

public func L(_ tr: @autoclosure () -> String, _ en: @autoclosure () -> String) -> String { Lang.turkish ? tr() : en() }
