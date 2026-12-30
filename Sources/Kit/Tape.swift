import AVFoundation
import Foundation

/// Çökmeye dayanıklı kayıt bandı: başlığı baştan "sonuna kadar oku" diyen bir CAF dosyası.
/// Uygulama, sistem ya da pil ne zaman giderse gitsin o ana kadarki ses okunur kalır.
/// Sol kanal mikrofon, sağ kanal sistem sesi; aynı dosyada oldukları için ayrı düşemezler.
public final class Tape {
    public static let rate = 48_000.0
    private let h: FileHandle
    public private(set) var frames = 0
    private var sinceSync = 0
    public let url: URL

    public init(url: URL) throws {
        self.url = url
        guard FileManager.default.createFile(atPath: url.path, contents: Self.header) else {
            throw Sound.Failure(L("Kayıt dosyası oluşturulamadı.", "Couldn't create the recording file."))
        }
        h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
    }

    private static var header: Data {
        var d = Data("caff".utf8)
        func be<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        be(UInt16(1)); be(UInt16(0))
        d.append(contentsOf: "desc".utf8); be(Int64(32))
        be(rate.bitPattern); d.append(contentsOf: "lpcm".utf8)
        be(UInt32(2)); be(UInt32(4)); be(UInt32(1)); be(UInt32(2)); be(UInt32(16))   // LE int16, 2 kanal
        d.append(contentsOf: "data".utf8); be(Int64(-1)); be(UInt32(0))
        return d
    }

    public func write(mic: UnsafePointer<Float>, system: UnsafePointer<Float>, count: Int) throws {
        var pcm = [Int16](repeating: 0, count: count * 2)
        for i in 0..<count {
            pcm[2 * i] = Int16(max(-1, min(1, mic[i])) * 32_767)
            pcm[2 * i + 1] = Int16(max(-1, min(1, system[i])) * 32_767)
        }
        try pcm.withUnsafeBytes { try h.write(contentsOf: $0) }
        frames += count; sinceSync += count
        if sinceSync > Int(Self.rate) * 5 { sinceSync = 0; try h.synchronize() }
    }

    public func silence(_ count: Int) throws {
        var left = count
        while left > 0 {
            let n = min(left, 1 << 16)
            try h.write(contentsOf: Data(count: n * 4)); frames += n; left -= n
        }
    }

    public func close() { try? h.synchronize(); try? h.close() }

    /// Bandı AAC'ye çevirir. Süre birebir doğrulanmadan bant silinmez.
    public static func compress(_ tape: URL, to out: URL) throws {
        let src = try AVAudioFile(forReading: tape)
        guard src.length > 0 else { throw Sound.Failure(L("Kayıt boş.", "The recording is empty.")) }
        let part = out.deletingLastPathComponent().appending(path: "part-" + out.lastPathComponent)
        try? FileManager.default.removeItem(at: part)
        try autoreleasepool {
            let dst = try AVAudioFile(forWriting: part, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: src.processingFormat.sampleRate,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            let buf = AVAudioPCMBuffer(pcmFormat: src.processingFormat, frameCapacity: 1 << 16)!
            while src.framePosition < src.length {
                try src.read(into: buf)
                if buf.frameLength == 0 { break }
                try dst.write(from: buf)
            }
        }
        let check = try AVAudioFile(forReading: part)
        guard abs(Double(check.length - src.length)) / src.processingFormat.sampleRate < 0.5 else {
            throw Sound.Failure(L("Sıkıştırılmış kopya eksik; özgün kayıt saklandı.", "The compressed copy is incomplete; the original was kept."))
        }
        _ = try FileManager.default.replaceItemAt(out, withItemAt: part)
        try FileManager.default.removeItem(at: tape)
    }
}

extension Tape {
    public static func seconds(_ url: URL) -> Double {
        let n = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return Double(max(0, n - 68)) / 4 / rate
    }
}
