// Draws the app icon (assets/icon-1024.png): the ghost cursor on a dark tile, with sound waves.
// Run: swift tools/make-icon.swift  (then make assets/Mousify.icns with iconutil)
import AppKit

let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let g = NSGraphicsContext.current!.cgContext

// tile: macOS-style rounded square with a soft dark gradient
let inset: CGFloat = 100, tile = CGRect(x: inset, y: inset, width: S - 2 * inset, height: S - 2 * inset)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
g.saveGState()
g.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: NSColor.black.withAlphaComponent(0.45).cgColor)
g.addPath(tilePath); g.setFillColor(NSColor.black.cgColor); g.fillPath()
g.restoreGState()
g.saveGState(); g.addPath(tilePath); g.clip()
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                      colors: [NSColor(white: 0.20, alpha: 1).cgColor, NSColor(white: 0.04, alpha: 1).cgColor] as CFArray,
                      locations: [0, 1])!
g.drawLinearGradient(grad, start: CGPoint(x: S / 2, y: tile.maxY), end: CGPoint(x: S / 2, y: tile.minY), options: [])
g.restoreGState()

// the pointer: classic arrow (tip top-left, notch at the bottom), rounded corners,
// black inside, a white rim, and a thin black outline around the rim
let k: CGFloat = 1.95, ox: CGFloat = 225, oy: CGFloat = 341        // scale and origin of the 176-unit-tall shape
func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * k, y: oy + y * k) }
// outline traced from the reference pointer (y-up units), drawn as a smooth curve through the midpoints
let outline: [(CGFloat, CGFloat)] = [(26.4,176.0), (31.0,174.0), (33.9,172.0), (36.4,170.0), (38.8,168.0), (41.2,166.0), (43.8,164.0), (46.1,162.0), (48.6,160.0), (51.0,158.0), (53.4,156.0), (55.8,154.0), (58.2,152.0), (60.6,150.0), (63.0,148.0), (65.5,146.0), (68.0,144.0), (70.4,142.0), (72.8,140.0), (75.3,138.0), (77.6,136.0), (80.0,134.0), (82.3,132.0), (84.8,130.0), (87.4,128.0), (89.7,126.0), (92.3,124.0), (94.6,122.0), (97.0,120.0), (99.5,118.0), (101.8,116.0), (104.2,114.0), (106.6,112.0), (109.1,110.0), (111.6,108.0), (113.9,106.0), (116.5,104.0), (118.8,102.0), (121.2,100.0), (123.7,98.0), (126.0,96.0), (128.5,94.0), (130.9,92.0), (133.3,90.0), (135.8,88.0), (138.2,86.0), (140.7,84.0), (142.8,82.0), (144.5,80.0), (145.8,78.0), (146.8,76.0), (147.4,74.0), (147.8,72.0), (148.0,70.0), (148.0,68.0), (147.6,66.0), (147.2,64.0), (146.3,62.0), (145.2,60.0), (143.8,58.0), (141.9,56.0), (139.3,54.0), (134.3,52.0), (81.0,50.0), (75.7,48.0), (72.1,46.0), (69.2,44.0), (66.8,42.0), (64.8,40.0), (63.1,38.0), (61.7,36.0), (60.0,34.0), (58.6,32.0), (57.0,30.0), (55.6,28.0), (54.0,26.0), (52.6,24.0), (50.9,22.0), (49.5,20.0), (47.9,18.0), (46.4,16.0), (44.9,14.0), (43.5,12.0), (41.9,10.0), (40.4,8.0), (38.8,6.0), (36.9,4.0), (34.3,2.0), (30.1,0.0), (19.5,0.0), (15.2,2.0), (12.6,4.0), (10.7,6.0), (9.2,8.0), (8.2,10.0), (7.6,12.0), (7.0,14.0), (6.8,16.0), (6.7,18.0), (6.7,20.0), (6.6,22.0), (6.5,24.0), (6.2,26.0), (6.0,28.0), (5.9,30.0), (5.9,32.0), (5.9,34.0), (5.8,36.0), (5.7,38.0), (5.7,40.0), (5.6,42.0), (5.5,44.0), (5.3,46.0), (5.1,48.0), (5.0,50.0), (4.9,52.0), (4.8,54.0), (4.8,56.0), (4.8,58.0), (4.7,60.0), (4.6,62.0), (4.5,64.0), (4.4,66.0), (4.2,68.0), (4.1,70.0), (4.0,72.0), (3.9,74.0), (3.8,76.0), (3.8,78.0), (3.7,80.0), (3.6,82.0), (3.5,84.0), (3.4,86.0), (3.3,88.0), (3.2,90.0), (3.0,92.0), (2.9,94.0), (2.8,96.0), (2.8,98.0), (2.7,100.0), (2.7,102.0), (2.6,104.0), (2.5,106.0), (2.4,108.0), (2.2,110.0), (2.0,112.0), (1.8,114.0), (1.8,116.0), (1.8,118.0), (1.7,120.0), (1.7,122.0), (1.6,124.0), (1.6,126.0), (1.5,128.0), (1.3,130.0), (1.1,132.0), (0.9,134.0), (0.9,136.0), (0.8,138.0), (0.7,140.0), (0.7,142.0), (0.6,144.0), (0.6,146.0), (0.5,148.0), (0.4,150.0), (0.2,152.0), (0.0,154.0), (0.0,156.0), (0.0,158.0), (0.5,160.0), (0.8,162.0), (1.6,164.0), (2.6,166.0), (3.7,168.0), (5.4,170.0), (7.4,172.0), (10.3,174.0), (14.8,176.0)]
let arrow: CGPath = {
    let q = outline.map { P($0.0, $0.1) }
    let n = q.count
    func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    let p = CGMutablePath()
    p.move(to: mid(q[n - 1], q[0]))
    for i in 0..<n { p.addQuadCurve(to: mid(q[i], q[(i + 1) % n]), control: q[i]) }
    p.closeSubpath()
    return p
}()
let rim: CGFloat = 26, line: CGFloat = 10
g.saveGState()
g.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: NSColor.black.withAlphaComponent(0.6).cgColor)
g.addPath(arrow); g.setStrokeColor(NSColor.black.cgColor); g.setLineWidth(2 * (rim + line)); g.setLineJoin(.round); g.strokePath()
g.restoreGState()
g.addPath(arrow); g.setStrokeColor(NSColor.white.cgColor); g.setLineWidth(2 * rim); g.setLineJoin(.round); g.strokePath()
// inside: the same dark gradient as the tile, a little stronger so it still reads as its own shape
g.saveGState(); g.addPath(arrow); g.clip()
let box = arrow.boundingBox
let inner = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                       colors: [NSColor(white: 0.30, alpha: 1).cgColor, NSColor(white: 0.02, alpha: 1).cgColor] as CFArray,
                       locations: [0, 1])!
g.drawLinearGradient(inner, start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY), options: [])
g.restoreGState()

// sound waves going out to the right of the cursor
let mid = CGPoint(x: P(55, 95).x + 55, y: P(55, 95).y)
g.setLineCap(.round)
for (i, r) in [CGFloat(250), 330, 410].enumerated() {
    let w = CGMutablePath()
    w.addArc(center: mid, radius: r, startAngle: -.pi * 0.2, endAngle: .pi * 0.2, clockwise: false)
    g.addPath(w)
    g.setStrokeColor(NSColor.white.withAlphaComponent(1 - CGFloat(i) * 0.28).cgColor)
    g.setLineWidth(34); g.strokePath()
}
img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "assets/icon-1024.png"
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
