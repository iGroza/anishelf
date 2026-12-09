#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// AniShelf Liquid Glass AppIcon Generator
// Concept: Deep indigo/violet ambient backdrop with three luminous Liquid Glass
// anime "shelf spines" and a crisp glowing play triangle emblem.

enum IconVariant {
    case iosAny
    case iosDark
    case iosTinted
    case macOS
}

func makeContext(size: Int) -> CGContext {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        fatalError("Failed to create CGContext")
    }
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    return ctx
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func drawGradient(
    in ctx: CGContext,
    colors: [CGColor],
    locations: [CGFloat],
    start: CGPoint,
    end: CGPoint
) {
    let space = CGColorSpaceCreateDeviceRGB()
    guard let grad = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations) else { return }
    ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func drawRadialGlow(
    in ctx: CGContext,
    center: CGPoint,
    radius: CGFloat,
    colors: [CGColor],
    locations: [CGFloat]
) {
    let space = CGColorSpaceCreateDeviceRGB()
    guard let grad = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations) else { return }
    ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
}

func renderIcon(size: Int, variant: IconVariant) -> CGImage {
    let ctx = makeContext(size: size)
    let s = CGFloat(size)

    // Normalize coordinate space to 1024x1024 (bottom-left origin)
    ctx.scaleBy(x: s / 1024.0, y: s / 1024.0)

    let canvasRect = CGRect(x: 0, y: 0, width: 1024, height: 1024)

    // For macOS, draw inside Apple's standard rounded squircle inset with soft drop shadow
    let clipPath: CGPath
    let contentScale: CGFloat
    let contentOffset: CGPoint
    if variant == .macOS {
        let insetRect = CGRect(x: 100, y: 100, width: 824, height: 824)
        clipPath = roundedRectPath(insetRect, radius: 185)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: color(0, 0, 0, 0.45))
        ctx.addPath(clipPath)
        ctx.setFillColor(color(0.05, 0.06, 0.14, 1))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.addPath(clipPath)
        ctx.clip()
        contentScale = 824.0 / 1024.0
        contentOffset = CGPoint(x: 100, y: 100)
    } else {
        clipPath = CGPath(rect: canvasRect, transform: nil)
        contentScale = 1.0
        contentOffset = .zero
    }

    ctx.saveGState()
    ctx.translateBy(x: contentOffset.x, y: contentOffset.y)
    ctx.scaleBy(x: contentScale, y: contentScale)

    // 1. Deep Indigo / Violet / Navy Backdrop
    switch variant {
    case .iosAny, .macOS:
        drawGradient(
            in: ctx,
            colors: [
                color(0.14, 0.11, 0.34, 1.0), // rich indigo-violet top-left
                color(0.06, 0.08, 0.20, 1.0), // deep navy center
                color(0.03, 0.06, 0.13, 1.0)  // midnight bottom-right
            ],
            locations: [0.0, 0.55, 1.0],
            start: CGPoint(x: 120, y: 1024),
            end: CGPoint(x: 920, y: 0)
        )
        // Teal & violet ambient light orbs behind glass
        drawRadialGlow(
            in: ctx,
            center: CGPoint(x: 760, y: 780),
            radius: 520,
            colors: [color(0.22, 0.88, 0.78, 0.42), color(0.22, 0.88, 0.78, 0.0)],
            locations: [0.0, 1.0]
        )
        drawRadialGlow(
            in: ctx,
            center: CGPoint(x: 240, y: 240),
            radius: 480,
            colors: [color(0.42, 0.30, 0.92, 0.36), color(0.42, 0.30, 0.92, 0.0)],
            locations: [0.0, 1.0]
        )
    case .iosDark:
        drawGradient(
            in: ctx,
            colors: [
                color(0.07, 0.07, 0.16, 1.0),
                color(0.03, 0.04, 0.09, 1.0),
                color(0.02, 0.03, 0.06, 1.0)
            ],
            locations: [0.0, 0.55, 1.0],
            start: CGPoint(x: 120, y: 1024),
            end: CGPoint(x: 920, y: 0)
        )
        drawRadialGlow(
            in: ctx,
            center: CGPoint(x: 740, y: 760),
            radius: 460,
            colors: [color(0.25, 0.92, 0.80, 0.34), color(0.25, 0.92, 0.80, 0.0)],
            locations: [0.0, 1.0]
        )
        drawRadialGlow(
            in: ctx,
            center: CGPoint(x: 250, y: 260),
            radius: 420,
            colors: [color(0.38, 0.28, 0.86, 0.25), color(0.38, 0.28, 0.86, 0.0)],
            locations: [0.0, 1.0]
        )
    case .iosTinted:
        // Monochrome grayscale for iOS Tinted mode
        drawGradient(
            in: ctx,
            colors: [
                color(0.14, 0.14, 0.14, 1.0),
                color(0.06, 0.06, 0.06, 1.0)
            ],
            locations: [0.0, 1.0],
            start: CGPoint(x: 0, y: 1024),
            end: CGPoint(x: 1024, y: 0)
        )
    }

    // 2. Subtle bottom shelf ledge (Liquid Glass bar)
    let shelfRect = CGRect(x: 170, y: 186, width: 684, height: 34)
    let shelfPath = roundedRectPath(shelfRect, radius: 17)
    ctx.saveGState()
    ctx.addPath(shelfPath)
    ctx.clip()
    if variant == .iosTinted {
        drawGradient(
            in: ctx,
            colors: [color(0.75, 0.75, 0.75, 0.32), color(0.55, 0.55, 0.55, 0.14)],
            locations: [0.0, 1.0],
            start: CGPoint(x: 170, y: 220),
            end: CGPoint(x: 854, y: 186)
        )
    } else {
        drawGradient(
            in: ctx,
            colors: [color(0.45, 0.95, 0.86, 0.38), color(0.38, 0.52, 0.96, 0.22)],
            locations: [0.0, 1.0],
            start: CGPoint(x: 170, y: 220),
            end: CGPoint(x: 854, y: 186)
        )
    }
    ctx.restoreGState()
    ctx.addPath(shelfPath)
    ctx.setStrokeColor(color(1, 1, 1, variant == .iosTinted ? 0.35 : 0.32))
    ctx.setLineWidth(3)
    ctx.strokePath()

    // Helper to draw a Liquid Glass vertical spine / frame
    func drawGlassFrame(
        rect: CGRect,
        radius: CGFloat,
        rotationDegrees: CGFloat = 0,
        topTint: CGColor,
        bottomTint: CGColor,
        rimAlpha: CGFloat
    ) {
        ctx.saveGState()
        if rotationDegrees != 0 {
            let cx = rect.midX
            let cy = rect.minY
            ctx.translateBy(x: cx, y: cy)
            ctx.rotate(by: rotationDegrees * .pi / 180.0)
            ctx.translateBy(x: -cx, y: -cy)
        }

        let path = roundedRectPath(rect, radius: radius)

        // Drop shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: color(0, 0, 0, 0.42))
        ctx.addPath(path)
        ctx.setFillColor(color(0.04, 0.06, 0.14, 0.25))
        ctx.fillPath()
        ctx.restoreGState()

        // Translucent glass body
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        drawGradient(
            in: ctx,
            colors: [topTint, bottomTint],
            locations: [0.0, 1.0],
            start: CGPoint(x: rect.minX, y: rect.maxY),
            end: CGPoint(x: rect.maxX, y: rect.minY)
        )
        // Top-left specular highlight sheen
        drawRadialGlow(
            in: ctx,
            center: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.maxY - rect.height * 0.12),
            radius: rect.height * 0.65,
            colors: [color(1, 1, 1, 0.28), color(1, 1, 1, 0.0)],
            locations: [0.0, 1.0]
        )
        ctx.restoreGState()

        // Crisp Liquid Glass rim border
        ctx.addPath(path)
        ctx.setStrokeColor(color(1, 1, 1, rimAlpha))
        ctx.setLineWidth(4.5)
        ctx.strokePath()

        ctx.restoreGState()
    }

    // 3. Left & Middle Glass Anime Spines (standing on shelf)
    if variant == .iosTinted {
        drawGlassFrame(
            rect: CGRect(x: 204, y: 244, width: 122, height: 500),
            radius: 34,
            topTint: color(0.85, 0.85, 0.85, 0.28),
            bottomTint: color(0.55, 0.55, 0.55, 0.12),
            rimAlpha: 0.42
        )
        drawGlassFrame(
            rect: CGRect(x: 348, y: 244, width: 132, height: 560),
            radius: 36,
            topTint: color(0.92, 0.92, 0.92, 0.34),
            bottomTint: color(0.65, 0.65, 0.65, 0.15),
            rimAlpha: 0.50
        )
        // Main Front Hero Glass Play Frame
        drawGlassFrame(
            rect: CGRect(x: 504, y: 244, width: 320, height: 590),
            radius: 68,
            topTint: color(0.96, 0.96, 0.96, 0.42),
            bottomTint: color(0.72, 0.72, 0.72, 0.18),
            rimAlpha: 0.70
        )
    } else {
        drawGlassFrame(
            rect: CGRect(x: 204, y: 244, width: 122, height: 500),
            radius: 34,
            topTint: color(0.58, 0.50, 0.98, 0.34),
            bottomTint: color(0.24, 0.22, 0.58, 0.18),
            rimAlpha: 0.34
        )
        drawGlassFrame(
            rect: CGRect(x: 348, y: 244, width: 132, height: 560),
            radius: 36,
            topTint: color(0.32, 0.76, 0.96, 0.38),
            bottomTint: color(0.18, 0.36, 0.72, 0.20),
            rimAlpha: 0.42
        )
        // Main Front Hero Glass Play Frame
        drawGlassFrame(
            rect: CGRect(x: 504, y: 244, width: 320, height: 590),
            radius: 68,
            topTint: color(0.34, 0.94, 0.84, 0.42),
            bottomTint: color(0.16, 0.44, 0.76, 0.24),
            rimAlpha: 0.58
        )
    }

    // 4. Luminous Rounded Play Triangle inside the Hero Glass Frame
    let cx: CGFloat = 672
    let cy: CGFloat = 539
    let triPath = CGMutablePath()
    let p1 = CGPoint(x: cx - 72, y: cy + 96)
    let p2 = CGPoint(x: cx - 72, y: cy - 96)
    let p3 = CGPoint(x: cx + 96, y: cy)
    let cornerR: CGFloat = 24

    triPath.move(to: CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2))
    triPath.addArc(tangent1End: p1, tangent2End: p3, radius: cornerR)
    triPath.addArc(tangent1End: p3, tangent2End: p2, radius: cornerR)
    triPath.addArc(tangent1End: p2, tangent2End: p1, radius: cornerR)
    triPath.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -8),
        blur: 24,
        color: variant == .iosTinted ? color(0, 0, 0, 0.45) : color(0.16, 0.92, 0.80, 0.55)
    )
    ctx.addPath(triPath)
    ctx.setFillColor(color(1, 1, 1, 0.96))
    ctx.fillPath()
    ctx.restoreGState()

    // Subtle inner glass highlight on macOS squircle rim
    ctx.restoreGState()
    if variant == .macOS {
        ctx.addPath(clipPath)
        ctx.setStrokeColor(color(1, 1, 1, 0.16))
        ctx.setLineWidth(3)
        ctx.strokePath()
    }

    guard let image = ctx.makeImage() else {
        fatalError("Failed to make CGImage")
    }
    return image
}

func savePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: image.width, height: image.height)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fatalError("PNG encode failed for \(url.path)")
    }
    try data.write(to: url)
}

let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let repoRoot = scriptDir.deletingLastPathComponent().deletingLastPathComponent()
let assetsDir = repoRoot.appendingPathComponent("AniShelf/Assets.xcassets", isDirectory: true)
let appIconDir = assetsDir.appendingPathComponent("AppIcon.appiconset", isDirectory: true)

try FileManager.default.createDirectory(at: appIconDir, withIntermediateDirectories: true)

// Write root Assets.xcassets Contents.json
let rootContents = """
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
"""
try rootContents.write(to: assetsDir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)

// Generate iOS 1024x1024 Any, Dark, Tinted
try savePNG(renderIcon(size: 1024, variant: .iosAny), to: appIconDir.appendingPathComponent("icon-ios-any.png"))
try savePNG(renderIcon(size: 1024, variant: .iosDark), to: appIconDir.appendingPathComponent("icon-ios-dark.png"))
try savePNG(renderIcon(size: 1024, variant: .iosTinted), to: appIconDir.appendingPathComponent("icon-ios-tinted.png"))

// Generate macOS icon sizes (16..512 @1x & @2x)
let macSizes: [(pt: Int, scale: Int)] = [
    (16, 1), (16, 2),
    (32, 1), (32, 2),
    (128, 1), (128, 2),
    (256, 1), (256, 2),
    (512, 1), (512, 2)
]
for entry in macSizes {
    let px = entry.pt * entry.scale
    let name = "icon-mac-\(entry.pt)@\(entry.scale)x.png"
    try savePNG(renderIcon(size: px, variant: .macOS), to: appIconDir.appendingPathComponent(name))
}

let appIconContents = """
{
  "images" : [
    {
      "filename" : "icon-ios-any.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "filename" : "icon-ios-dark.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "tinted"
        }
      ],
      "filename" : "icon-ios-tinted.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "filename" : "icon-mac-16@1x.png",
      "idiom" : "mac",
      "scale" : "1x",
      "size" : "16x16"
    },
    {
      "filename" : "icon-mac-16@2x.png",
      "idiom" : "mac",
      "scale" : "2x",
      "size" : "16x16"
    },
    {
      "filename" : "icon-mac-32@1x.png",
      "idiom" : "mac",
      "scale" : "1x",
      "size" : "32x32"
    },
    {
      "filename" : "icon-mac-32@2x.png",
      "idiom" : "mac",
      "scale" : "2x",
      "size" : "32x32"
    },
    {
      "filename" : "icon-mac-128@1x.png",
      "idiom" : "mac",
      "scale" : "1x",
      "size" : "128x128"
    },
    {
      "filename" : "icon-mac-128@2x.png",
      "idiom" : "mac",
      "scale" : "2x",
      "size" : "128x128"
    },
    {
      "filename" : "icon-mac-256@1x.png",
      "idiom" : "mac",
      "scale" : "1x",
      "size" : "256x256"
    },
    {
      "filename" : "icon-mac-256@2x.png",
      "idiom" : "mac",
      "scale" : "2x",
      "size" : "256x256"
    },
    {
      "filename" : "icon-mac-512@1x.png",
      "idiom" : "mac",
      "scale" : "1x",
      "size" : "512x512"
    },
    {
      "filename" : "icon-mac-512@2x.png",
      "idiom" : "mac",
      "scale" : "2x",
      "size" : "512x512"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
"""
try appIconContents.write(to: appIconDir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("Generated AppIcon assets in \(appIconDir.path)")
