import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let folder = URL(fileURLWithPath: ".build/AppIcon.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let w = s * scale
        let space = CGColorSpaceCreateDeviceRGB()
        let c = CGContext(
            data: nil, width: w, height: w, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: CGFloat(w) / 1024, y: CGFloat(w) / 1024)
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
            CGColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1)
        }
        func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> CGPath {
            CGPath(
                roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: radius,
                cornerHeight: radius, transform: nil)
        }
        func gradient(_ path: CGPath, _ top: CGColor, _ bottom: CGColor) {
            c.saveGState()
            c.addPath(path)
            c.clip()
            let box = path.boundingBox
            c.drawLinearGradient(
                CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1])!,
                start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY), options: [])
            c.restoreGState()
        }
        let ink = color(22, 47, 91)
        let white = color(248, 252, 255)
        c.setShadow(offset: CGSize(width: 0, height: -16), blur: 28, color: CGColor(gray: 0, alpha: 0.28))
        c.addPath(rounded(94, 94, 836, 836, 191))
        c.setFillColor(ink)
        c.fillPath()
        c.setShadow(offset: .zero, blur: 0, color: nil)
        gradient(rounded(94, 94, 836, 836, 191), color(63, 185, 241), color(29, 65, 162))
        gradient(rounded(242, 232, 538, 548, 82), white, color(194, 222, 255))
        gradient(rounded(205, 666, 614, 135, 40), white, color(229, 247, 255))
        c.setFillColor(ink)
        c.addPath(rounded(323, 541, 154, 46, 22))
        c.fillPath()
        for j in 0..<7 {
            c.addPath(rounded(CGFloat(551 + 44 * (j % 2)), CGFloat(773 - 39 * j), 68, 31, 7))
            c.fillPath()
        }
        c.setStrokeColor(ink)
        c.setLineWidth(48)
        c.setLineCap(.round)
        c.move(to: CGPoint(x: 684, y: 317))
        c.addLine(to: CGPoint(x: 795, y: 207))
        c.strokePath()
        c.setFillColor(color(255, 186, 67))
        c.fillEllipse(in: CGRect(x: 473, y: 273, width: 282, height: 282))
        c.strokeEllipse(in: CGRect(x: 473, y: 273, width: 282, height: 282))
        c.setStrokeColor(white)
        c.setLineWidth(25)
        c.addArc(
            center: CGPoint(x: 614, y: 414), radius: 79, startAngle: 1.55, endAngle: 2.87, clockwise: false)
        c.strokePath()
        let dest = folder.appendingPathComponent("icon_\(s)x\(s)" + (scale == 2 ? "@2x" : "") + ".png")
        let output = CGImageDestinationCreateWithURL(
            dest as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(output, c.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(output))
    }
}
func big(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
var body = Data()
for (key, s) in [
    ("icp4", "16x16"), ("icp5", "32x32"), ("icp6", "32x32@2x"), ("ic07", "128x128"), ("ic08", "256x256"),
    ("ic09", "512x512"), ("ic10", "512x512@2x"), ("ic11", "16x16@2x"), ("ic12", "32x32@2x"),
    ("ic13", "128x128@2x"), ("ic14", "256x256@2x"),
] {
    let png = try Data(contentsOf: folder.appendingPathComponent("icon_\(s).png"))
    body += Data(key.utf8) + big(png.count + 8) + png
}
try (Data("icns".utf8) + big(body.count + 8) + body).write(
    to: URL(fileURLWithPath: "LookZip/Resources/AppIcon.icns"))
