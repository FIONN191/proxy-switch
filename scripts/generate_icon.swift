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

// Deep navy -> electric blue gradient (lite.ego.app)
let colors = [
    NSColor(srgbRed: 0.082, green: 0.133, blue: 0.337, alpha: 1.0).cgColor, // #152256
    NSColor(srgbRed: 0.110, green: 0.196, blue: 0.455, alpha: 1.0).cgColor, // #1C3274
    NSColor(srgbRed: 0.031, green: 0.502, blue: 0.969, alpha: 1.0).cgColor, // #0880F7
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
NSColor.white.withAlphaComponent(0.24).setStroke()
ringPath.lineWidth = 8
ringPath.stroke()
cg.restoreGState()

// Central switch pills (two crisp capsule tracks representing safe exclusive switch)
func drawCapsuleTrack(y: CGFloat, knobOnRight: Bool, accent: NSColor) {
    let w: CGFloat = 480
    let h: CGFloat = 156
    let x = (CGFloat(size) - w) / 2.0
    let rect = CGRect(x: x, y: y, width: w, height: h)
    let track = NSBezierPath(roundedRect: rect, xRadius: h / 2, yRadius: h / 2)
    NSColor.white.withAlphaComponent(knobOnRight ? 0.22 : 0.12).setFill()
    track.fill()
    NSColor.white.withAlphaComponent(0.35).setStroke()
    track.lineWidth = 4
    track.stroke()

    let knobSize: CGFloat = 112
    let margin = (h - knobSize) / 2
    let kx = knobOnRight ? (rect.maxX - knobSize - margin) : (rect.minX + margin)
    let ky = rect.minY + margin
    let knob = NSBezierPath(ovalIn: CGRect(x: kx, y: ky, width: knobSize, height: knobSize))
    accent.setFill()
    knob.fill()
}

drawCapsuleTrack(y: 545, knobOnRight: true, accent: NSColor(srgbRed: 0.969, green: 0.980, blue: 1.0, alpha: 1.0))
drawCapsuleTrack(y: 325, knobOnRight: false, accent: NSColor(srgbRed: 0.200, green: 0.706, blue: 0.404, alpha: 1.0))

NSGraphicsContext.restoreGraphicsState()

let pngData = rep.representation(using: .png, properties: [:])!
try pngData.write(to: URL(fileURLWithPath: outPath))
print("Generated icon:", outPath)
