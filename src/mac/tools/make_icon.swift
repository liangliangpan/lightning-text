// Draw each representation directly at its native resolution. The T crossbar
// and the lightning stem share one outline so the mark also works at 16 px.
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

func draw(_ points: Int, scale: Int) throws {
    let n = points * scale
    let inset = [16: 2, 32: 3, 64: 7, 128: 13, 256: 25, 512: 50, 1024: 100][n]!
    let context = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                            space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let unit = CGFloat(n - inset * 2) / 1000
    context.translateBy(x: CGFloat(inset), y: CGFloat(n - inset))
    context.scaleBy(x: unit, y: -unit)
    let tile = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                      cornerWidth: 225, cornerHeight: 225, transform: nil)
    context.addPath(tile)
    context.clip()
    // Use uniform scanlines to avoid noisy gradient dithering in the ICNS.
    func shade(_ top: Int, _ middle: Int, _ bottom: Int, from: CGFloat, via: CGFloat, to: CGFloat) {
        for row in 0..<(n - 2 * inset) {
            let y = (CGFloat(row) + 0.5) / unit
            let (a, b) = y < via ? (top, middle) : (middle, bottom)
            let t = y < via ? max(0, (y - from) / (via - from)) : min(1, (y - via) / (to - via))
            func channel(_ shift: Int) -> CGFloat {
                (CGFloat((a >> shift) & 255) * (1 - t) + CGFloat((b >> shift) & 255) * t) / 255
            }
            context.setFillColor(red: channel(16), green: channel(8), blue: channel(0), alpha: 1)
            context.fill(CGRect(x: 0, y: CGFloat(row) / unit, width: 1000, height: 1 / unit))
        }
    }
    shade(0x37383f, 0x25262b, 0x1b1c20, from: 0, via: 550, to: 1000)
    let bolt = CGMutablePath()
    let barTop: CGFloat = n == 16 ? 166.67 : 174
    let barBottom: CGFloat = n == 16 ? 333.33 : 325
    bolt.move(to: CGPoint(x: 218, y: barTop))
    for (x, y): (CGFloat, CGFloat) in [(868, barTop), (799, barBottom), (624, barBottom),
                                      (534, 464), (715, 464), (318, 885), (441, 601),
                                      (277, 601), (412, barBottom), (149, barBottom)] {
        bolt.addLine(to: CGPoint(x: x, y: y))
    }
    bolt.closeSubpath()
    context.addPath(bolt)
    context.clip()
    shade(0xffe46a, 0xffd43b, 0xff9500, from: 174, via: 452, to: 830)
    let image = NSBitmapImageRep(cgImage: context.makeImage()!)
    let suffix = scale == 1 ? "" : "@2x"
    let file = folder.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
    try image.representation(using: .png, properties: [:])!.write(to: file, options: .atomic)
}

for size in [16, 32, 128, 256, 512] {
    try draw(size, scale: 1)
    try draw(size, scale: 2)
}
