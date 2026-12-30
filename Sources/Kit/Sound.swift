import AVFoundation
import Accelerate

/// Diskteki 16 kHz mono Float32 örneklere belleğe almadan erişim.
public final class Samples: @unchecked Sendable {
    public static let rate = 16_000
    private let data: Data
    public let count: Int
    public init(url: URL) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        count = data.count / 4
    }
    /// Aralık dışı kısımlar sessizlikle dolar.
    public func read(_ from: Int, _ n: Int) -> [Float] {
        var out = [Float](repeating: 0, count: max(0, n))
        let a = max(0, from), b = min(count, from + n)
        guard b > a else { return out }
        data.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Float.self).baseAddress!
            out.withUnsafeMutableBufferPointer { ($0.baseAddress! + (a - from)).update(from: src + a, count: b - a) }
        }
        return out
    }
    public var seconds: Double { Double(count) / Double(Self.rate) }
}

/// Sıralı Float32 yazıcı.
public final class SampleWriter {
    private let h: FileHandle
    public init(_ url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        h = try FileHandle(forWritingTo: url)
    }
    public func write(_ x: [Float]) throws { try x.withUnsafeBytes { try h.write(contentsOf: $0) } }
    public func close() { try? h.close() }
}

public enum Sound {
    public struct Failure: LocalizedError {
        public var errorDescription: String?
        public init(_ s: String) { errorDescription = s }
    }

    /// Herhangi bir ses dosyasının tek kanalını 16 kHz mono ham dosyaya akıtarak yazar.
    /// `channel` nil ise kanallar ortalanır.
    public static func decode(_ url: URL, channel: Int?, to out: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let inF = file.processingFormat
        guard file.length > 0 else { throw Failure(L("Ses dosyası boş: \(url.lastPathComponent)", "The audio file is empty: \(url.lastPathComponent)")) }
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inF.sampleRate, channels: 1, interleaved: false)!
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let conv = AVAudioConverter(from: mono, to: target)!
        conv.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        let w = try SampleWriter(out); defer { w.close() }
        let block: AVAudioFrameCount = 1 << 17
        let buf = AVAudioPCMBuffer(pcmFormat: inF, frameCapacity: block)!
        var ended = false
        while !ended {
            try autoreleasepool {
                var failure: Error?
                let o = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 1 << 16)!
                var err: NSError?
                let st = conv.convert(to: o, error: &err) { _, status in
                    if file.framePosition >= file.length { status.pointee = .endOfStream; return nil }
                    do { try file.read(into: buf, frameCount: block) } catch { failure = error; status.pointee = .endOfStream; return nil }
                    if buf.frameLength == 0 { status.pointee = .endOfStream; return nil }
                    let n = Int(buf.frameLength), ch = Int(inF.channelCount), src = buf.floatChannelData!
                    let m = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buf.frameLength)!
                    m.frameLength = buf.frameLength
                    let dst = m.floatChannelData![0]
                    if let c = channel { dst.update(from: src[min(c, ch - 1)], count: n) }
                    else {
                        vDSP_vclr(dst, 1, vDSP_Length(n))
                        for c in 0..<ch { vDSP_vadd(dst, 1, src[c], 1, dst, 1, vDSP_Length(n)) }
                        var k = 1 / Float(ch); vDSP_vsmul(dst, 1, &k, dst, 1, vDSP_Length(n))
                    }
                    status.pointee = .haveData
                    return m
                }
                if let failure { throw failure }
                if let err { throw err }
                if o.frameLength > 0 {
                    try w.write(Array(UnsafeBufferPointer(start: o.floatChannelData![0], count: Int(o.frameLength))))
                }
                if st == .endOfStream || st == .error { ended = true }
            }
        }
    }

    public static func rms(_ x: [Float]) -> Float {
        guard !x.isEmpty else { return 0 }
        var v: Float = 0; vDSP_rmsqv(x, 1, &v, vDSP_Length(x.count)); return v
    }
    public static func dB(_ v: Float) -> Float { 20 * log10(max(v, 1e-9)) }
}
