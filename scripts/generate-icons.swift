#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: generate-icons.swift <source-image> <output-dir>\n", stderr)
    exit(1)
}

let sourcePath = CommandLine.arguments[1]
let outputDir = CommandLine.arguments[2]
let fm = FileManager.default
try? fm.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

guard let srcImage = NSImage(contentsOfFile: sourcePath),
      let cgSource = srcImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Error: could not load source image at \(sourcePath)\n", stderr)
    exit(1)
}

// Center-crop the largest 1:1 square from the source image (no artificial inset seam or color shift).
let srcW = cgSource.width
let srcH = cgSource.height
let side = min(srcW, srcH)
let cropRect = CGRect(
    x: (srcW - side) / 2,
    y: (srcH - side) / 2,
    width: side,
    height: side
)
guard let squareCrop = cgSource.cropping(to: cropRect) else {
    fputs("Error: failed to center-crop image\n", stderr)
    exit(1)
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func renderIcon(size: Int, outerInsetRatio: CGFloat, cornerRatio: CGFloat) -> CGImage? {
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let s = CGFloat(size)
    let inset = s * outerInsetRatio
    let tileRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = tileRect.width * cornerRatio
    let clipPath = CGPath(roundedRect: tileRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Subtle drop shadow for macOS app icon HIG proportions when outerInsetRatio > 0
    if outerInsetRatio > 0.01 {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -s * 0.014),
            blur: s * 0.026,
            color: CGColor(colorSpace: sRGB, components: [0, 0, 0, 0.30])!
        )
        ctx.addPath(clipPath)
        ctx.setFillColor(CGColor(colorSpace: sRGB, components: [0, 0, 0, 1])!)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // Clip to rounded square and draw the original square artwork 100% edge-to-edge
    // so there is zero color mismatch, zero seam, and zero edge tint shift.
    ctx.saveGState()
    ctx.addPath(clipPath)
    ctx.clip()
    ctx.draw(squareCrop, in: tileRect)
    ctx.restoreGState()

    return ctx.makeImage()
}

func encodePNG(_ image: CGImage) -> Data {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fputs("Error: failed to encode PNG\n", stderr)
        exit(1)
    }
    return data
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

// 1. Tight-cropped high-res brand emblem for Top Tab Bar & Menu Bar (full-bleed, zero edge seam)
if let brandImg = renderIcon(size: 256, outerInsetRatio: 0.0, cornerRatio: 0.22) {
    try! encodePNG(brandImg).write(to: URL(fileURLWithPath: "\(outputDir)/BrandLogo.png"))
}

// 2. Direct macOS .icns generation (all standard Retina & 1x PNG chunks, full-bleed inside squircle)
let icnsChunks: [(String, Int)] = [
    ("icp4", 16),
    ("ic11", 32),
    ("icp5", 32),
    ("ic12", 64),
    ("icp6", 64),
    ("ic07", 128),
    ("ic13", 256),
    ("ic08", 256),
    ("ic14", 512),
    ("ic09", 512),
    ("ic10", 1024)
]

var pngCache: [Int: Data] = [:]
var body = Data()
for (tag, px) in icnsChunks {
    let pngData: Data
    if let cached = pngCache[px] {
        pngData = cached
    } else if let img = renderIcon(size: px, outerInsetRatio: 0.085, cornerRatio: 0.225) {
        pngData = encodePNG(img)
        pngCache[px] = pngData
    } else {
        continue
    }
    body.append(contentsOf: tag.utf8)
    appendUInt32BE(UInt32(8 + pngData.count), to: &body)
    body.append(pngData)
}

var icnsData = Data("icns".utf8)
appendUInt32BE(UInt32(8 + body.count), to: &icnsData)
icnsData.append(body)

try! icnsData.write(to: URL(fileURLWithPath: "\(outputDir)/AppIcon.icns"))
print("Generated seamless sRGB BrandLogo.png and AppIcon.icns in \(outputDir)")
