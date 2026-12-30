import AppKit

// iOS のアイコン。角丸と影は iOS が付けるので、Mac 版（Resources/icon/render-icon.swift）と同じ絵を全面に描く。
// 使い方: swift ios/render-icon.swift <出力.png>
let S = 1024
let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
let all = NSRect(x: 0, y: 0, width: S, height: S)
NSGradient(starting: NSColor(srgbRed: 1.00, green: 0.824, blue: 0.369, alpha: 1),
           ending: NSColor(srgbRed: 0.961, green: 0.620, blue: 0.043, alpha: 1))!.draw(in: all, angle: -90)
NSColor(srgbRed: 0.086, green: 0.098, blue: 0.122, alpha: 1).setFill()
// Mac 版は 1024 の中の 824 に描いているので、その分だけ広げる
let k: CGFloat = 1024 / 824
for (x, h) in [(250, 100), (330, 260), (410, 420), (490, 540), (570, 380), (650, 200), (730, 80)] as [(CGFloat, CGFloat)] {
    let r = NSRect(x: 512 + (x - 512) * k, y: 512 - h * k / 2, width: 44 * k, height: h * k)
    NSBezierPath(roundedRect: r, xRadius: 22 * k, yRadius: 22 * k).fill()
}
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
