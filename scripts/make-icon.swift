// Crops the glowing rounded square (with its glow) out of the source PNG, makes the black
// background transparent, and places the body at ~824×824 on a 1024×1024 canvas (macOS icon grid).
//   swift scripts/make-icon.swift <source.png> <out-1024.png>
import AppKit
import CoreGraphics

let args = CommandLine.arguments
guard args.count == 3, let src = NSImage(contentsOfFile: args[1]),
      let cg = src.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <source.png> <out.png>\n".utf8)); exit(2)
}

func rgba(_ image: CGImage) -> (UnsafeMutablePointer<UInt8>, Int, Int) {
    let w = image.width, h = image.height
    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h * 4)
    let ctx = CGContext(data: buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (buf, w, h)
}

// 1. Body bounds: the bright neon outline (max channel > 0.55), row/column extents.
let (px, w, h) = rgba(cg)
var minX = w, maxX = 0, minY = h, maxY = 0
for y in 0..<h { for x in 0..<w {
    let i = (y * w + x) * 4
    if max(px[i], px[i + 1], px[i + 2]) > 140 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
} }
let bodyW = Double(maxX - minX), bodyH = Double(maxY - minY)
let body = max(bodyW, bodyH)
let cx = Double(minX + maxX) / 2, cy = Double(minY + maxY) / 2
FileHandle.standardError.write(Data("body \(Int(bodyW))×\(Int(bodyH)) at (\(minX),\(minY))\n".utf8))

// 2. Render onto 1024 canvas, body scaled to 824.
let N = 1024, target = 824.0
let scale = target / body
let out = UnsafeMutablePointer<UInt8>.allocate(capacity: N * N * 4)
let ctx = CGContext(data: out, width: N, height: N, bitsPerComponent: 8, bytesPerRow: N * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high
let dw = Double(w) * scale, dh = Double(h) * scale
// CGContext origin is bottom-left; the scan above used top-left rows of the bitmap, which CGContext also
// stores top row first, so flip cy.
ctx.draw(cg, in: CGRect(x: Double(N) / 2 - cx * scale, y: Double(N) / 2 - (Double(h) - cy) * scale, width: dw, height: dh))

// 3. Alpha: opaque inside the rounded body; outside, alpha follows brightness so the glow stays
//    and the black background becomes transparent.
let half = target / 2, radius = target * 0.225
func insideRoundedRect(_ x: Double, _ y: Double) -> Double {
    let dx = max(abs(x - Double(N) / 2) - (half - radius), 0)
    let dy = max(abs(y - Double(N) / 2) - (half - radius), 0)
    let d = (dx * dx + dy * dy).squareRoot() - radius // < 0 inside
    return min(1, max(0, 0.5 - d / 3)) // ~3 px soft edge
}
for y in 0..<N { for x in 0..<N {
    let i = (y * N + x) * 4
    let r = Double(out[i]), g = Double(out[i + 1]), b = Double(out[i + 2])
    let inside = insideRoundedRect(Double(x) + 0.5, Double(y) + 0.5)
    let glow = min(1, max(0, (max(r, g, b) - 18) / 150))
    let a = max(inside, glow * glow)
    // premultiplied: scale colour down with alpha relative to the opaque source
    out[i] = UInt8(r * a); out[i + 1] = UInt8(g * a); out[i + 2] = UInt8(b * a); out[i + 3] = UInt8(a * 255)
} }

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
