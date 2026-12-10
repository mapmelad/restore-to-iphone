import AppKit

let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)

let background = NSBezierPath(roundedRect: CGRect(x: 86, y: 86, width: 852, height: 852),
                              xRadius: 202, yRadius: 202)
NSGradient(starting: NSColor(srgbRed: 0.13, green: 0.22, blue: 0.56, alpha: 1),
           ending: NSColor(srgbRed: 0.34, green: 0.49, blue: 1, alpha: 1))!.draw(in: background, angle: 54)

let phone = NSBezierPath(roundedRect: CGRect(x: 348, y: 242, width: 328, height: 540),
                         xRadius: 67, yRadius: 67)
NSColor.white.withAlphaComponent(0.12).setFill()
phone.fill()
NSColor.white.setStroke()
phone.lineWidth = 31
phone.stroke()

let speaker = NSBezierPath(roundedRect: CGRect(x: 479, y: 727, width: 66, height: 17),
                           xRadius: 8, yRadius: 8)
NSColor.white.withAlphaComponent(0.86).setFill()
speaker.fill()

let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 512, y: 640))
arrow.line(to: NSPoint(x: 512, y: 438))
arrow.move(to: NSPoint(x: 431, y: 514))
arrow.line(to: NSPoint(x: 512, y: 433))
arrow.line(to: NSPoint(x: 593, y: 514))
arrow.move(to: NSPoint(x: 424, y: 377))
arrow.line(to: NSPoint(x: 600, y: 377))
arrow.lineWidth = 36
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
NSColor.white.setStroke()
arrow.stroke()
NSGraphicsContext.restoreGraphicsState()

try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
