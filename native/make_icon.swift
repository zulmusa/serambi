// Renders the Serambi app icon at 1024x1024 to the path given on the CLI.
// Drawn rather than shipped so it can be regenerated at any size later.
import Cocoa

let out = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "/tmp/serambi-icon.png"

let px = 1024
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else { exit(1) }

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// ---- rounded squircle with the accent gradient
let plate = NSBezierPath(
    roundedRect: NSRect(x: 64, y: 64, width: 896, height: 896),
    xRadius: 224, yRadius: 224
)
let grad = NSGradient(colors: [
    NSColor(srgbRed: 0.20, green: 0.71, blue: 0.95, alpha: 1.0),
    NSColor(srgbRed: 0.10, green: 0.50, blue: 0.84, alpha: 1.0),
])
grad?.draw(in: plate, angle: -70)

// ---- speech bubble
NSColor.white.setFill()
let bubble = NSBezierPath(
    roundedRect: NSRect(x: 236, y: 388, width: 552, height: 316),
    xRadius: 104, yRadius: 104
)
bubble.fill()

// tail: a small wedge under the left of the bubble
let tail = NSBezierPath()
tail.move(to: NSPoint(x: 350, y: 404))
tail.line(to: NSPoint(x: 286, y: 316))
tail.line(to: NSPoint(x: 452, y: 404))
tail.close()
tail.fill()

// ---- reply arrow (accent), drawn inside the bubble
let accent = NSColor(srgbRed: 0.13, green: 0.55, blue: 0.86, alpha: 1.0)
accent.setStroke()
accent.setFill()

let shaft = NSBezierPath()
shaft.lineWidth = 40
shaft.lineCapStyle = .round
shaft.move(to: NSPoint(x: 474, y: 546))
shaft.curve(
    to: NSPoint(x: 636, y: 546),
    controlPoint1: NSPoint(x: 536, y: 622),
    controlPoint2: NSPoint(x: 600, y: 604)
)
shaft.stroke()

let head = NSBezierPath()
head.move(to: NSPoint(x: 392, y: 546))
head.line(to: NSPoint(x: 486, y: 632))
head.line(to: NSPoint(x: 486, y: 460))
head.close()
head.fill()

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try? png.write(to: URL(fileURLWithPath: out))
print("wrote \(out) (\(png.count) bytes)")
