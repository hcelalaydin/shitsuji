import SwiftUI
import Kit

extension Color {
    init(_ hex: UInt32) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { a in
            NSColor(Color(a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light))
        })
    }
}

/// Doğal boyalar. Her renk bir kişidir; başka hiçbir şey için kullanılmaz.
struct Dye: Equatable {
    var deep: UInt32, main: UInt32, pale: UInt32
    static let madder = Dye(deep: 0x8E1B24, main: 0xC8312F, pale: 0xF0907A)      // kökboya — sen
    static let others = [
        Dye(deep: 0x16306B, main: 0x2B56A8, pale: 0x8FB4E8),                     // çivit
        Dye(deep: 0xB57A0C, main: 0xEDB02B, pale: 0xF9DC8C),                     // muhabbet çiçeği
        Dye(deep: 0x1D5240, main: 0x2F8063, pale: 0x93CDB0),                     // ceviz yaprağı
        Dye(deep: 0x7A3563, main: 0xB45A92, pale: 0xE8B0D2),                     // koşnil
        Dye(deep: 0x1C6A7A, main: 0x3CA0B0, pale: 0xA6DCE2),                     // gök
        Dye(deep: 0x5B3A26, main: 0x94623F, pale: 0xD3AC88),                     // ceviz kabuğu
    ]
    static let raw = Dye(deep: 0x8A8C90, main: 0xA9ABAF, pale: 0xCFD1D4)         // boyanmamış yün

    static func of(_ id: String, in people: [Person]) -> Dye {
        if id == "me" { return madder }
        let k = people.filter { $0.id != "me" }.firstIndex { $0.id == id } ?? 0
        return others[k % others.count]
    }
    /// Yazı rengi olarak, zemine göre okunur ton.
    var ink: Color { Color(light: deep, dark: pale) }
    var fill: Color { Color(main) }
}

enum Tone {
    static let wall = Color(light: 0xFBFBFA, dark: 0x131417)
    static let card = Color(light: 0xF1F2F2, dark: 0x1D1F23)
    static let ink = Color(light: 0x17181B, dark: 0xF2F2F0)
    static let soft = Color(light: 0x5E6168, dark: 0xA3A6AD)
    static let line = Color(light: 0xDFE1E2, dark: 0x2C2F35)
    static let ground = Color(light: 0x1E2130, dark: 0x252838)                   // kilimin zemini
    static let red = Color(Dye.madder.main)
}

extension Font {
    /// Dar ve ağır: dokunmuş bir şerit gibi duran başlık.
    static func title(_ s: CGFloat) -> Font { .system(size: s, weight: .heavy).width(.compressed) }
    static func label(_ s: CGFloat = 13, _ w: Font.Weight = .medium) -> Font { .system(size: s, weight: w) }
}

func clock(_ s: Double) -> String {
    let t = Int(s); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}
func span(_ s: Double) -> String {
    let m = Int((s / 60).rounded())
    return m < 1 ? L("\(Int(s)) sn", "\(Int(s)) s") : m < 60 ? L("\(m) dk", "\(m) min") : m % 60 == 0 ? L("\(m / 60) sa", "\(m / 60) h") : L("\(m / 60) sa \(m % 60) dk", "\(m / 60) h \(m % 60) min")
}
