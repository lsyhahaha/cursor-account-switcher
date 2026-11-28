import AppKit

let size = 1024
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: r, green: g, blue: b, alpha: a)
}
func tile(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}
let background = tile(CGRect(x: 85, y: 85, width: 854, height: 854), radius: 190)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0.02, 0.05, 0.19, 0.36))
context.setFillColor(color(0.12, 0.18, 0.55))
context.addPath(background)
context.fillPath()
context.restoreGState()
context.saveGState()
context.addPath(background)
context.clip()
let gradient = CGGradient(colorsSpace: context.colorSpace,
                          colors: [color(0.33, 0.43, 0.95), color(0.14, 0.20, 0.62)] as CFArray,
                          locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 230, y: 930),
                           end: CGPoint(x: 810, y: 100), options: [])
context.restoreGState()

let back = tile(CGRect(x: 370, y: 390, width: 368, height: 307), radius: 64)
context.setFillColor(color(0.56, 0.84, 1))
context.addPath(back)
context.fillPath()

let front = tile(CGRect(x: 261, y: 292, width: 369, height: 307), radius: 66)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -10), blur: 18, color: color(0.03, 0.09, 0.36, 0.32))
context.setFillColor(color(0.96, 0.98, 1))
context.addPath(front)
context.fillPath()
context.restoreGState()

context.setFillColor(color(0.21, 0.30, 0.76))
context.fillEllipse(in: CGRect(x: 408, y: 458, width: 75, height: 75))
let shoulders = tile(CGRect(x: 367, y: 361, width: 157, height: 68), radius: 34)
context.addPath(shoulders)
context.fillPath()

let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
