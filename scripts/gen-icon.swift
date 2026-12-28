#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let size = 1024
let width = size
let height = size

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: width,
    height: height,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("Failed to create CGContext\n", stderr)
    exit(1)
}

let rect = CGRect(x: 0, y: 0, width: width, height: height)
ctx.clear(rect)

// Standard macOS icon canvas margin (~824x824 centered inside 1024x1024)
let inset: CGFloat = 100
let cardRect = rect.insetBy(dx: inset, dy: inset)
let cornerRadius: CGFloat = 185

let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

// Outer subtle drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: CGColor(red: 0.04, green: 0.07, blue: 0.16, alpha: 0.45))
ctx.addPath(cardPath)
ctx.setFillColor(CGColor(red: 0.10, green: 0.15, blue: 0.30, alpha: 1.0))
ctx.fillPath()
ctx.restoreGState()

// Clip to rounded icon body
ctx.saveGState()
ctx.addPath(cardPath)
ctx.clip()

// Rich deep indigo -> royal blue -> cyan-teal gradient background
let bgColors = [
    CGColor(red: 0.08, green: 0.11, blue: 0.24, alpha: 1.0),
    CGColor(red: 0.14, green: 0.24, blue: 0.54, alpha: 1.0),
    CGColor(red: 0.10, green: 0.46, blue: 0.78, alpha: 1.0)
] as CFArray
let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0])!
ctx.drawLinearGradient(
    bgGradient,
    start: CGPoint(x: cardRect.minX, y: cardRect.minY),
    end: CGPoint(x: cardRect.maxX, y: cardRect.maxY),
    options: []
)

// Soft radial highlight near top-left
let glowColors = [
    CGColor(red: 0.48, green: 0.80, blue: 1.0, alpha: 0.35),
    CGColor(red: 0.48, green: 0.80, blue: 1.0, alpha: 0.0)
] as CFArray
let glowGradient = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0])!
ctx.drawRadialGradient(
    glowGradient,
    startCenter: CGPoint(x: cardRect.minX + 240, y: cardRect.maxY - 180),
    startRadius: 0,
    endCenter: CGPoint(x: cardRect.minX + 240, y: cardRect.maxY - 180),
    endRadius: 520,
    options: [.drawsBeforeStartLocation]
)

// Subtle translucent keycap frame inside the icon
let keycapRect = cardRect.insetBy(dx: 112, dy: 112)
let keycapPath = CGPath(roundedRect: keycapRect, cornerWidth: 110, cornerHeight: 110, transform: nil)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.08))
ctx.addPath(keycapPath)
ctx.fillPath()
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
ctx.setLineWidth(5)
ctx.addPath(keycapPath)
ctx.strokePath()

// Draw crisp glowing fork symbol as one unified transparency layer (no overlapping shadows at junction)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(red: 0.02, green: 0.08, blue: 0.22, alpha: 0.48))
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
ctx.setStrokeColor(CGColor(red: 0.96, green: 0.98, blue: 1.0, alpha: 0.98))
ctx.setLineWidth(54)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

let cx = cardRect.midX
let stemBottom = cardRect.minY + 230
let forkY = cardRect.midY - 25
let branchTop = cardRect.maxY - 245
let leftX = cx - 155
let rightX = cx + 155

// Main stem + left branch + right branch in one unified path
ctx.beginPath()
ctx.move(to: CGPoint(x: cx, y: stemBottom))
ctx.addLine(to: CGPoint(x: cx, y: forkY))
ctx.addCurve(
    to: CGPoint(x: leftX, y: branchTop),
    control1: CGPoint(x: cx, y: forkY + 125),
    control2: CGPoint(x: leftX, y: branchTop - 120)
)
ctx.move(to: CGPoint(x: cx, y: forkY))
ctx.addCurve(
    to: CGPoint(x: rightX, y: branchTop),
    control1: CGPoint(x: cx, y: forkY + 125),
    control2: CGPoint(x: rightX, y: branchTop - 120)
)
ctx.strokePath()

// Left arrowhead
let arrowSize: CGFloat = 58
ctx.beginPath()
ctx.move(to: CGPoint(x: leftX - arrowSize, y: branchTop - arrowSize * 0.72))
ctx.addLine(to: CGPoint(x: leftX, y: branchTop + 10))
ctx.addLine(to: CGPoint(x: leftX + arrowSize, y: branchTop - arrowSize * 0.72))
ctx.strokePath()

// Right arrowhead (accent cyan-mint tint for the second branch)
ctx.setStrokeColor(CGColor(red: 0.56, green: 0.95, blue: 0.98, alpha: 1.0))
ctx.beginPath()
ctx.move(to: CGPoint(x: rightX - arrowSize, y: branchTop - arrowSize * 0.72))
ctx.addLine(to: CGPoint(x: rightX, y: branchTop + 10))
ctx.addLine(to: CGPoint(x: rightX + arrowSize, y: branchTop - arrowSize * 0.72))
ctx.strokePath()

// Origin node dot at bottom of stem
ctx.setFillColor(CGColor(red: 0.98, green: 0.99, blue: 1.0, alpha: 1.0))
let dotRadius: CGFloat = 34
ctx.fillEllipse(in: CGRect(x: cx - dotRadius, y: stemBottom - dotRadius, width: dotRadius * 2, height: dotRadius * 2))
ctx.endTransparencyLayer()
ctx.restoreGState()

// Crisp top-edge glass rim highlight
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.28))
ctx.setLineWidth(6)
ctx.addPath(cardPath)
ctx.strokePath()
ctx.restoreGState()

guard let cgImage = ctx.makeImage() else {
    fputs("Failed to make CGImage\n", stderr)
    exit(1)
}
let rep = NSBitmapImageRep(cgImage: cgImage)
guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try png.write(to: URL(fileURLWithPath: outPath))
print("Wrote icon PNG to \(outPath)")
