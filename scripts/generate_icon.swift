#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output.icns>\n", stderr)
    exit(1)
}

let outputICNSURL = URL(fileURLWithPath: CommandLine.arguments[1])

func renderIconPNG(pixelSize: Int) -> Data {
    let s = CGFloat(pixelSize)
    let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: bitmapInfo
    ) else {
        fatalError("Failed to create CGContext")
    }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let inset = s * 0.095
    let tileRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerR = tileRect.width * 0.225
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.025), blur: s * 0.05, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45))
    ctx.addPath(tilePath)
    ctx.setFillColor(CGColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.05, green: 0.08, blue: 0.15, alpha: 1.0),
        CGColor(red: 0.09, green: 0.15, blue: 0.27, alpha: 1.0),
        CGColor(red: 0.07, green: 0.21, blue: 0.31, alpha: 1.0)
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: tileRect.minX, y: tileRect.minY),
            end: CGPoint(x: tileRect.maxX, y: tileRect.maxY),
            options: []
        )
    }

    let glowColors = [
        CGColor(red: 0.20, green: 0.85, blue: 0.88, alpha: 0.34),
        CGColor(red: 0.32, green: 0.48, blue: 0.96, alpha: 0.12),
        CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.0)
    ] as CFArray
    let center = CGPoint(x: s * 0.5, y: s * 0.5)
    if let glow = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0.0, 0.5, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: center, startRadius: 0,
            endCenter: center, endRadius: tileRect.width * 0.48,
            options: []
        )
    }

    let ringR = tileRect.width * 0.34
    let ringWidth = max(1.5, tileRect.width * 0.055)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.12))
    ctx.setLineWidth(ringWidth)
    ctx.addArc(center: center, radius: ringR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()

    ctx.saveGState()
    let arcPath = CGMutablePath()
    arcPath.addArc(center: center, radius: ringR, startAngle: .pi * 0.65, endAngle: -.pi * 0.65, clockwise: true)
    let strokedArc = arcPath.copy(strokingWithWidth: ringWidth, lineCap: .round, lineJoin: .round, miterLimit: 4)
    ctx.addPath(strokedArc)
    ctx.clip()
    let arcColors = [
        CGColor(red: 0.18, green: 0.92, blue: 0.83, alpha: 1.0),
        CGColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1.0),
        CGColor(red: 0.51, green: 0.55, blue: 0.97, alpha: 1.0)
    ] as CFArray
    if let arcGrad = CGGradient(colorsSpace: cs, colors: arcColors, locations: [0.0, 0.5, 1.0]) {
        ctx.drawLinearGradient(
            arcGrad,
            start: CGPoint(x: center.x - ringR, y: center.y + ringR),
            end: CGPoint(x: center.x + ringR, y: center.y - ringR),
            options: []
        )
    }
    ctx.restoreGState()

    let dropW = tileRect.width * 0.28
    let dropH = tileRect.width * 0.38
    let dropTop = CGPoint(x: center.x, y: center.y + dropH * 0.52)
    let dropBottom = CGPoint(x: center.x, y: center.y - dropH * 0.46)

    let dropPath = CGMutablePath()
    dropPath.move(to: dropTop)
    dropPath.addCurve(
        to: dropBottom,
        control1: CGPoint(x: center.x + dropW * 0.15, y: center.y + dropH * 0.15),
        control2: CGPoint(x: center.x + dropW * 0.78, y: center.y - dropH * 0.32)
    )
    dropPath.addCurve(
        to: dropTop,
        control1: CGPoint(x: center.x - dropW * 0.78, y: center.y - dropH * 0.32),
        control2: CGPoint(x: center.x - dropW * 0.15, y: center.y + dropH * 0.15)
    )
    dropPath.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.035, color: CGColor(red: 0.15, green: 0.90, blue: 0.85, alpha: 0.55))
    ctx.addPath(dropPath)
    ctx.setFillColor(CGColor(red: 0.3, green: 0.9, blue: 0.9, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(dropPath)
    ctx.clip()
    let dropColors = [
        CGColor(red: 0.82, green: 0.99, blue: 0.98, alpha: 1.0),
        CGColor(red: 0.25, green: 0.89, blue: 0.88, alpha: 1.0),
        CGColor(red: 0.24, green: 0.52, blue: 0.96, alpha: 1.0)
    ] as CFArray
    if let dropGrad = CGGradient(colorsSpace: cs, colors: dropColors, locations: [0.0, 0.45, 1.0]) {
        ctx.drawLinearGradient(
            dropGrad,
            start: CGPoint(x: center.x - dropW * 0.25, y: dropTop.y),
            end: CGPoint(x: center.x + dropW * 0.25, y: dropBottom.y),
            options: []
        )
    }

    let specRect = CGRect(
        x: center.x - dropW * 0.24,
        y: center.y - dropH * 0.16,
        width: dropW * 0.16,
        height: dropH * 0.26
    )
    ctx.saveGState()
    ctx.translateBy(x: specRect.midX, y: specRect.midY)
    ctx.rotate(by: -0.22)
    ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.55))
    ctx.fillEllipse(in: CGRect(x: -specRect.width / 2, y: -specRect.height / 2, width: specRect.width, height: specRect.height))
    ctx.restoreGState()
    ctx.restoreGState()

    ctx.addPath(tilePath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.22))
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()

    ctx.restoreGState()

    let outData = NSMutableData()
    guard let cgImg = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithData(outData as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Failed to encode PNG")
    }
    CGImageDestinationAddImage(dest, cgImg, nil)
    guard CGImageDestinationFinalize(dest) else {
        fatalError("Failed to finalize PNG")
    }
    return outData as Data
}

let icnsEntries: [(String, Int)] = [
    ("icp4", 16),
    ("ic11", 32),
    ("icp5", 32),
    ("ic12", 64),
    ("ic07", 128),
    ("ic13", 256),
    ("ic08", 256),
    ("ic14", 512),
    ("ic09", 512),
    ("ic10", 1024)
]

func bigEndianUInt32(_ value: UInt32) -> Data {
    var be = value.bigEndian
    return Data(bytes: &be, count: 4)
}

var body = Data()
for (osType, px) in icnsEntries {
    let png = renderIconPNG(pixelSize: px)
    body.append(Data(osType.utf8))
    body.append(bigEndianUInt32(UInt32(8 + png.count)))
    body.append(png)
}

var icns = Data("icns".utf8)
icns.append(bigEndianUInt32(UInt32(8 + body.count)))
icns.append(body)

try FileManager.default.createDirectory(at: outputICNSURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try icns.write(to: outputICNSURL, options: .atomic)
print("Generated AppIcon.icns (\(icns.count) bytes) at \(outputICNSURL.path)")
