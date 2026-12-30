// swift scripts/icon.swift çıktı.iconset — uygulama simgesi: tek bir kilim göbeği.
import AppKit
let out = URL(fileURLWithPath: CommandLine.arguments[1]); try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
func c(_ h: Int, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a) }
func draw(_ px: Int) -> Data {
    let g = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(px) / 1024; g.scaleBy(x: s, y: s)
    let r = CGRect(x: 100, y: 100, width: 824, height: 824)
    g.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 24 * s, color: c(0, 0.35))
    g.addPath(CGPath(roundedRect: r, cornerWidth: 186, cornerHeight: 186, transform: nil)); g.setFillColor(c(0x1E2130)); g.fillPath()
    g.setShadow(offset: .zero, blur: 0); g.addPath(CGPath(roundedRect: r, cornerWidth: 186, cornerHeight: 186, transform: nil)); g.clip()
    let n = px < 64 ? 13 : 27, k = 824 / CGFloat(n), m = n / 2
    // Halkalar: göbeğin dışından içine; köşelerde çivit yarım göbekler.
    let big: [Int] = [0x8E1B24, 0xC8312F, 0xC8312F, 0x1E2130, 0xF0907A, 0xF0907A, 0xC8312F, 0xC8312F, 0x1E2130, 0x1E2130, 0xEDB02B, 0xEDB02B, 0xEDB02B]
    let small: [Int] = [0xC8312F, 0xC8312F, 0x1E2130, 0xF0907A, 0xEDB02B, 0xEDB02B]
    for y in 0..<n { for x in 0..<n {
        let d = abs(x - m) + abs(y - m), top = px < 64 ? 5 : 12
        var col = 0x1E2130
        if d <= top { let i = top - d; col = px < 64 ? small[min(i, small.count - 1)] : big[min(i, big.count - 1)] }
        else { let e = d - top - (px < 64 ? 2 : 3); if e >= 0 { col = e == 0 ? 0x16306B : e < 4 ? 0x2B56A8 : e == 4 ? 0x1E2130 : 0x8FB4E8 } }
        g.setFillColor(c(col)); g.fill(CGRect(x: 100 + CGFloat(x) * k, y: 100 + CGFloat(y) * k, width: k + 0.5, height: k + 0.5))
        if px >= 128 { g.setFillColor(c(0, 0.16)); g.fill(CGRect(x: 100 + CGFloat(x) * k, y: 100 + CGFloat(y) * k, width: k, height: k * 0.12)); if x % 2 == 0 { g.setFillColor(c(0xFFFFFF, 0.06)); g.fill(CGRect(x: 100 + CGFloat(x) * k, y: 100 + CGFloat(y) * k, width: k, height: k)) } }
    } }
    return NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] { for f in [1, 2] { try! draw(s * f).write(to: out.appending(path: "icon_\(s)x\(s)\(f == 2 ? "@2x" : "").png")) } }
