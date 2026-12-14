#!/usr/bin/env swift

// Generates the Mississipeer app icon set from the owner's logo artwork.
//
// Source: docs/Icon logo/Mississippeer icon.png (3000×3000, transparent outside
// the circle). The editable original is the .pxd beside it.
//
// Usage (from Mississipeer/):
//   swift Scripts/generate-app-icon.swift \
//     [output-directory] [source-png]
// Defaults: Resources/Assets.xcassets/AppIcon.appiconset and
// "../docs/Icon logo/Mississippeer icon.png".
//
// macOS variants keep the circular logo on a transparent canvas, scaled so the
// circle sits inside Apple's ~824/1024 icon grid. The iOS 1024 marketing icon is
// an opaque white square with no alpha channel, because the system applies the
// mask itself and App Store validation rejects alpha in the marketing icon.
// File names match the existing Contents.json, which is not rewritten.

import AppKit
import CoreGraphics

let arguments = CommandLine.arguments
let outputDirectory = arguments.count > 1
    ? arguments[1] : "Resources/Assets.xcassets/AppIcon.appiconset"
let sourcePath = arguments.count > 2
    ? arguments[2] : "../docs/Icon logo/Mississippeer icon.png"

/// Share of the canvas the source image occupies on macOS (its circle fills ~95%
/// of the source, so the circle lands near the 824/1024 grid).
let macFraction: CGFloat = 0.845
/// Share of the canvas on iOS, leaving margin inside the rounded-rect mask.
let iosFraction: CGFloat = 0.88

guard let source = NSImage(contentsOfFile: sourcePath) else {
    FileHandle.standardError.write("Cannot read source image at \(sourcePath)\n".data(using: .utf8)!)
    exit(1)
}
var sourceRect = NSRect(origin: .zero, size: source.size)
guard let logo = source.cgImage(forProposedRect: &sourceRect, context: nil, hints: nil) else {
    FileHandle.standardError.write("Cannot decode source image\n".data(using: .utf8)!)
    exit(1)
}

func render(pixels: Int, fraction: CGFloat, opaque: Bool, fileName: String) {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let alphaInfo = opaque
        ? CGImageAlphaInfo.noneSkipLast.rawValue
        : CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
        bytesPerRow: 0, space: colorSpace, bitmapInfo: alphaInfo
    ) else { fatalError("Cannot create a \(pixels)px context") }
    context.interpolationQuality = .high
    if opaque {
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    }
    let side = CGFloat(pixels) * fraction
    let inset = (CGFloat(pixels) - side) / 2
    context.draw(logo, in: CGRect(x: inset, y: inset, width: side, height: side))

    let representation = NSBitmapImageRep(cgImage: context.makeImage()!)
    let data = representation.representation(using: .png, properties: [:])!
    let url = URL(fileURLWithPath: outputDirectory).appendingPathComponent(fileName)
    do {
        try data.write(to: url)
    } catch {
        FileHandle.standardError.write("Cannot write \(url.path): \(error)\n".data(using: .utf8)!)
        exit(1)
    }
}

for points in [16, 32, 128, 256, 512] {
    render(pixels: points, fraction: macFraction, opaque: false,
           fileName: "icon_\(points)x\(points).png")
    render(pixels: points * 2, fraction: macFraction, opaque: false,
           fileName: "icon_\(points)x\(points)@2x.png")
}
render(pixels: 1024, fraction: iosFraction, opaque: true, fileName: "icon_ios_1024.png")
print("Wrote icon set to \(outputDirectory)")
