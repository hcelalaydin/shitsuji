import Foundation

/// Yarım saniyelik ses gücü izi; kilimin motif yüksekliği buradan gelir. 0…255.
public struct Profile: Codable, Sendable {
    public static let step = 0.5
    public var mic: [UInt8]
    public var system: [UInt8]
    public init(mic: [UInt8] = [], system: [UInt8] = []) { self.mic = mic; self.system = system }

    public static func level(_ rms: Float) -> UInt8 {
        UInt8(max(0, min(255, (Sound.dB(rms) + 60) / 45 * 255)))      // −60…−15 dBFS
    }
    public static func measure(_ s: Samples) -> [UInt8] {
        let n = Int(step * Double(Samples.rate))
        return stride(from: 0, to: s.count, by: n).map { level(Sound.rms(s.read($0, min(n, s.count - $0)))) }
    }

    /// Kanal güçlerinden kaba tahmin: hoparlörden mikrofona sızan ses "sen" sayılmaz.
    public static func mine(_ mic: Double, _ system: Double) -> Bool { system < 0.3 ? mic > system : mic > system + 0.18 }
}
