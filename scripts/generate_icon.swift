import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_png_path>\n", stderr)
    exit(1)
}

let outPath = CommandLine.arguments[1]
let size = 1024
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
let cg = ctx.cgContext

let canvas = CGRect(x: 0, y: 0, width: size, height: size)
let pad: CGFloat = 72
let box = canvas.insetBy(dx: pad, dy: pad)
let cornerRadius: CGFloat = 210

// Continuous superellipse-style rounded rect clip
let bgPath = NSBezierPath(roundedRect: box, xRadius: cornerRadius, yRadius: cornerRadius)
bgPath.addClip()

// Pure monochrome obsidian -> charcoal gradient
let colors = [
    NSColor(srgbRed: 0.045, green: 0.045, blue: 0.045, alpha: 1.0).cgColor, // #0B0B0B
    NSColor(srgbRed: 0.105, green: 0.105, blue: 0.105, alpha: 1.0).cgColor, // #1B1B1B
    NSColor(srgbRed: 0.185, green: 0.185, blue: 0.185, alpha: 1.0).cgColor, // #2F2F2F
] as CFArray
let locs: [CGFloat] = [0.0, 0.52, 1.0]
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs)!
cg.drawLinearGradient(
    gradient,
    start: CGPoint(x: box.minX, y: box.minY),
    end: CGPoint(x: box.maxX, y: box.maxY),
    options: []
)

// Subtle crisp white inner ring
cg.saveGState()
let ringPath = NSBezierPath(roundedRect: box.insetBy(dx: 4, dy: 4), xRadius: cornerRadius - 4, yRadius: cornerRadius - 4)
NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.22).setStroke()
ringPath.lineWidth = 8
ringPath.stroke()
cg.restoreGState()

// Central switch pills (high-contrast monochrome black & white exclusive switch)
func drawCapsuleTrack(y: CGFloat, knobOnRight: Bool) {
    let w: CGFloat = 480
    let h: CGFloat = 156
    let x = (CGFloat(size) - w) / 2.0
    let rect = CGRect(x: x, y: y, width: w, height: h)
    let track = NSBezierPath(roundedRect: rect, xRadius: h / 2, yRadius: h / 2)

    if knobOnRight {
        NSColor(srgbRed: 0.965, green: 0.965, blue: 0.965, alpha: 1.0).setFill()
        track.fill()
    } else {
        NSColor(srgbRed: 0.14, green: 0.14, blue: 0.14, alpha: 1.0).setFill()
        track.fill()
        NSColor(srgbRed: 0.88, green: 0.88, blue: 0.88, alpha: 0.85).setStroke()
        track.lineWidth = 8
        track.stroke()
    }

    let knobSize: CGFloat = 112
    let margin = (h - knobSize) / 2
    let kx = knobOnRight ? (rect.maxX - knobSize - margin) : (rect.minX + margin)
    let ky = rect.minY + margin
    let knob = NSBezierPath(ovalIn: CGRect(x: kx, y: ky, width: knobSize, height: knobSize))
    let knobColor = knobOnRight
        ? NSColor(srgbRed: 0.075, green: 0.075, blue: 0.075, alpha: 1.0)
        : NSColor(srgbRed: 0.965, green: 0.965, blue: 0.965, alpha: 1.0)
    knobColor.setFill()
    knob.fill()
}

drawCapsuleTrack(y: 545, knobOnRight: true)
drawCapsuleTrack(y: 325, knobOnRight: false)

NSGraphicsContext.restoreGraphicsState()

let pngData = rep.representation(using: .png, properties: [:])!
try pngData.write(to: URL(fileURLWithPath: outPath))
print("Generated icon:", outPath)
