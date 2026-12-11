import AppKit
import CoreText

// Editable vector artwork. Render every representation directly at its target
// resolution instead of repeatedly scaling a bitmap. No external dependencies.
let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Resources/AppIcon.iconset")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [
        CGFloat((hex >> 16) & 255) / 255,
        CGFloat((hex >> 8) & 255) / 255,
        CGFloat(hex & 255) / 255,
        alpha
    ])!
}

let font = CTFontCreateWithName("AppleSDGothicNeo-Bold" as CFString, 700, nil)
var character: UniChar = 0xD55C // 한: a single NFC Hangul syllable.
var glyph = CGGlyph()
guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1),
      let letter = CTFontCreatePathForGlyph(font, glyph, nil) else {
    fatalError("The system Korean font must provide the 한 glyph")
}

func render(points: Int, scale: Int) throws -> Data {
    let pixels = points * scale
    let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
        bytesPerRow: pixels * 4, space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    context.setShouldAntialias(true)
    let tile = CGPath(
        roundedRect: CGRect(x: 96, y: 100, width: 832, height: 832),
        cornerWidth: 190, cornerHeight: 190, transform: nil
    )

    // A restrained shadow and a bright blue face match the app's existing mark.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -13), blur: 25, color: color(0x102B50, alpha: 0.24))
    context.addPath(tile)
    context.setFillColor(color(0x1678E4))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(tile)
    context.clip()
    let blue = CGGradient(colorsSpace: colorSpace,
                          colors: [color(0x31B8FF), color(0x118CEE), color(0x1755CF)] as CFArray,
                          locations: [0, 0.46, 1])!
    context.drawLinearGradient(blue, start: CGPoint(x: 300, y: 932), end: CGPoint(x: 710, y: 100),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    let light = CGGradient(colorsSpace: colorSpace,
                           colors: [color(0xFFFFFF, alpha: 0.20), color(0xFFFFFF, alpha: 0)] as CFArray,
                           locations: [0, 1])!
    context.drawRadialGradient(light, startCenter: CGPoint(x: 280, y: 850), startRadius: 0,
                               endCenter: CGPoint(x: 280, y: 850), endRadius: 650, options: [])
    context.restoreGState()
    context.addPath(tile)
    context.setStrokeColor(color(0xFFFFFF, alpha: 0.23))
    context.setLineWidth(3)
    context.strokePath()

    // At 16 pt the single syllable gets all the space; the badge would otherwise
    // become noise. Larger sizes retain the complete "normalized and ready" mark.
    let compact = points == 16
    let bounds = letter.boundingBoxOfPath
    let targetHeight: CGFloat = compact ? 555 : 470
    let factor = min((compact ? 570 : 512) / bounds.width, targetHeight / bounds.height)
    let center = compact ? CGPoint(x: 512, y: 520) : CGPoint(x: 484, y: 579)
    var transform = CGAffineTransform(a: factor, b: 0, c: 0, d: factor,
                                     tx: center.x - bounds.midX * factor,
                                     ty: center.y - bounds.midY * factor)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -4), blur: 6, color: color(0x05378C, alpha: 0.18))
    context.addPath(letter.copy(using: &transform)!)
    context.setFillColor(color(0xFFFFFF))
    context.fillPath()
    context.restoreGState()

    if !compact {
        let badge = CGRect(x: 676, y: 156, width: 184, height: 184)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -4), blur: 12, color: color(0x00367C, alpha: 0.24))
        context.setFillColor(color(0x95F0D5))
        context.fillEllipse(in: badge)
        context.restoreGState()
        context.setStrokeColor(color(0xDBFFF4, alpha: 0.70))
        context.setLineWidth(3)
        context.strokeEllipse(in: badge.insetBy(dx: 1.5, dy: 1.5))
        context.setStrokeColor(color(0x075C6F))
        context.setLineWidth(22)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.move(to: CGPoint(x: 726, y: 248))
        context.addLine(to: CGPoint(x: 756, y: 218))
        context.addLine(to: CGPoint(x: 812, y: 276))
        context.strokePath()
    }

    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let png = try render(points: points, scale: scale)
        try png.write(to: output.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
        if points == 512 && scale == 2 {
            try png.write(to: output.deletingLastPathComponent().appendingPathComponent("AppIcon.png"))
        }
    }
}
print("Rendered 10 icon representations and a 1024 px preview.")
