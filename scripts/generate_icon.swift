#!/usr/bin/env swift
import Cocoa

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_path.tiff>\n", stderr)
    exit(1)
}
let outPath = CommandLine.arguments[1]

func renderRep(pixelSize: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: 18, height: 18)

    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx

    let rect = NSRect(x: 1, y: 1, width: 16, height: 16)
    let path = NSBezierPath(roundedRect: rect, xRadius: 3.8, yRadius: 3.8)
    NSColor.black.setFill()
    path.fill()

    // Draw crisp "译" cut out in white inside rounded badge (works cleanly as macOS menu bar icon)
    ctx.cgContext.setBlendMode(.destinationOut)
    let glyph = "译" as NSString
    let font = NSFont.systemFont(ofSize: 11.5, weight: .bold)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.black
    ]
    let size = glyph.size(withAttributes: attrs)
    let drawRect = NSRect(
        x: (18 - size.width) / 2.0,
        y: (18 - size.height) / 2.0 - 0.5,
        width: size.width,
        height: size.height
    )
    glyph.draw(in: drawRect, withAttributes: attrs)

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let rep1x = renderRep(pixelSize: 18)
let rep2x = renderRep(pixelSize: 36)

let image = NSImage(size: NSSize(width: 18, height: 18))
image.isTemplate = true
image.addRepresentation(rep1x)
image.addRepresentation(rep2x)

guard let tiff = image.tiffRepresentation else {
    fputs("Failed to generate TIFF representation\n", stderr)
    exit(1)
}
try tiff.write(to: URL(fileURLWithPath: outPath))
print("Generated icon at \(outPath)")
