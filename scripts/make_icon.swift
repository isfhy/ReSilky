// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: make_icon.swift <iconset_dir>\n", stderr)
    exit(1)
}

let iconsetPath = CommandLine.arguments[1]
let fm = FileManager.default
try fm.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

private func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

private func squirclePath(rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let cg = CGContext(
              data: nil,
              width: size,
              height: size,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: colorSpace,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else {
        return nil
    }

    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)
    cg.clear(CGRect(x: 0, y: 0, width: s, height: s))

    let pad = s * 0.08
    let rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let corner = rect.width * 0.225
    let squircle = squirclePath(rect: rect, radius: corner)

    // 1. Flat deep midnight navy base + top geometric sheen (zero full-frame dithering gradients)
    cg.saveGState()
    cg.addPath(squircle)
    cg.clip()

    cg.setFillColor(rgba(0.027, 0.063, 0.141, 1.0)) // #071024
    cg.fill(rect)

    // Upper diagonal geometric highlight layer
    let sheen = CGMutablePath()
    sheen.move(to: CGPoint(x: rect.minX, y: rect.maxY))
    sheen.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
    sheen.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.54))
    sheen.addQuadCurve(
        to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.36),
        control: CGPoint(x: s * 0.48, y: s * 0.62)
    )
    sheen.closeSubpath()
    cg.setFillColor(rgba(0.063, 0.137, 0.278, 1.0)) // #102347
    cg.addPath(sheen)
    cg.fillPath()

    // 2. Concentric flat translucent glow discs (high PNG compressibility, zero Gaussian blur noise)
    let center = CGPoint(x: s * 0.5, y: s * 0.5)
    let outerGlowR = s * 0.36
    cg.setFillColor(rgba(0.133, 0.773, 0.369, 0.09))
    cg.fillEllipse(in: CGRect(x: center.x - outerGlowR, y: center.y - outerGlowR, width: outerGlowR * 2, height: outerGlowR * 2))

    let innerGlowR = s * 0.24
    cg.setFillColor(rgba(0.220, 0.741, 0.973, 0.12))
    cg.fillEllipse(in: CGRect(x: center.x - innerGlowR, y: center.y - innerGlowR, width: innerGlowR * 2, height: innerGlowR * 2))

    // 3. Base glass ring
    let ringRadius = s * 0.275
    let ringWidth = max(1.8, s * 0.056)
    cg.setStrokeColor(rgba(1.0, 1.0, 1.0, 0.14))
    cg.setLineWidth(ringWidth)
    cg.addArc(center: center, radius: ringRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    cg.strokePath()

    // 4. Segmented 270-degree emerald -> sky arc (flat solid strokes with round caps)
    cg.setLineCap(.round)
    cg.setLineWidth(ringWidth)

    // Emerald segment
    cg.setStrokeColor(rgba(0.133, 0.773, 0.369, 1.0)) // #22C55E
    cg.addArc(center: center, radius: ringRadius, startAngle: .pi * 0.68, endAngle: -.pi * 0.08, clockwise: true)
    cg.strokePath()

    // Sky cyan highlight segment
    cg.setStrokeColor(rgba(0.220, 0.741, 0.973, 1.0)) // #38BDF8
    cg.addArc(center: center, radius: ringRadius, startAngle: -.pi * 0.06, endAngle: -.pi * 0.82, clockwise: true)
    cg.strokePath()

    // 5. Centered speed bolt with crisp solid offset backing (zero blur shadow)
    func makeBolt(dx: CGFloat, dy: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: s * 0.535 + dx, y: s * 0.675 + dy))
        p.addLine(to: CGPoint(x: s * 0.402 + dx, y: s * 0.482 + dy))
        p.addLine(to: CGPoint(x: s * 0.502 + dx, y: s * 0.482 + dy))
        p.addLine(to: CGPoint(x: s * 0.465 + dx, y: s * 0.325 + dy))
        p.addLine(to: CGPoint(x: s * 0.598 + dx, y: s * 0.518 + dy))
        p.addLine(to: CGPoint(x: s * 0.498 + dx, y: s * 0.518 + dy))
        p.closeSubpath()
        return p
    }

    if size >= 32 {
        cg.setFillColor(rgba(0.055, 0.455, 0.255, 0.85))
        cg.addPath(makeBolt(dx: 0, dy: -s * 0.014))
        cg.fillPath()
    }

    cg.setFillColor(rgba(0.973, 0.980, 0.988, 1.0)) // #F8FAFC
    cg.addPath(makeBolt(dx: 0, dy: 0))
    cg.fillPath()

    cg.restoreGState()

    // 6. Dual-contrast edge rim for sharp Finder / Dock visibility on both light and dark wallpapers
    let outerRim = squirclePath(rect: rect, radius: corner)
    cg.setStrokeColor(rgba(0.01, 0.03, 0.08, 0.72))
    cg.setLineWidth(max(1.0, s * 0.018))
    cg.addPath(outerRim)
    cg.strokePath()

    let inset = max(1.0, s * 0.012)
    let innerRect = rect.insetBy(dx: inset, dy: inset)
    let innerRim = squirclePath(rect: innerRect, radius: max(2.0, corner - inset))
    cg.setStrokeColor(rgba(1.0, 1.0, 1.0, 0.26))
    cg.setLineWidth(max(0.8, s * 0.011))
    cg.addPath(innerRim)
    cg.strokePath()

    guard let image = cg.makeImage() else { return nil }
    let outData = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(
        outData,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else { return nil }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return outData as Data
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in specs {
    guard let data = renderIcon(size: px) else {
        fputs("Failed to render \(name)\n", stderr)
        exit(1)
    }
    let url = URL(fileURLWithPath: iconsetPath).appendingPathComponent(name)
    try data.write(to: url)
}
