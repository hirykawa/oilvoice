import AppKit

// OilVoice のアプリアイコン（B 案：アンバーのタイル × 波形）を 1024 px の PNG に描く。
// 使い方: swift Resources/icon/render-icon.swift <出力.png>
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let S: CGFloat = 1024

/// macOS のアイコンの外形（1024 の中に 824 の、なめらかな角丸四角）
func squircle(_ r: NSRect) -> NSBezierPath {
    // 角の丸みが直線へなめらかにつながるスーパー楕円（n = 5）を点で近似する
    let p = NSBezierPath()
    let a = r.width / 2, b = r.height / 2, cx = r.midX, cy = r.midY, n: CGFloat = 5
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = cx + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        let y = cy + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        if i == 0 { p.move(to: NSPoint(x: x, y: y)) } else { p.line(to: NSPoint(x: x, y: y)) }
    }
    p.close()
    return p
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: S, height: S)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high

let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = squircle(body)

// 影（macOS のアイコンの決まりに合わせた、下向きの柔らかい影）
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor(white: 0, alpha: 0.28)
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.shadowBlurRadius = 24
shadow.set()
NSColor(srgbRed: 0.96, green: 0.62, blue: 0.04, alpha: 1).setFill()
shape.fill()
NSGraphicsContext.restoreGraphicsState()

// 地：上が明るいアンバー、下が濃いアンバー
NSGraphicsContext.saveGraphicsState()
shape.addClip()
NSGradient(starting: NSColor(srgbRed: 1.00, green: 0.824, blue: 0.369, alpha: 1),
           ending: NSColor(srgbRed: 0.961, green: 0.620, blue: 0.043, alpha: 1))!.draw(in: body, angle: -90)

// 波形：7 本の棒（座標は SVG と同じ。SVG は上が 0 なので上下を反転する）
NSColor(srgbRed: 0.086, green: 0.098, blue: 0.122, alpha: 1).setFill()
let bars: [(CGFloat, CGFloat)] = [(250, 100), (330, 260), (410, 420), (490, 540), (570, 380), (650, 200), (730, 80)]
for (x, h) in bars {
    let r = NSRect(x: x, y: 512 - h / 2, width: 44, height: h)
    NSBezierPath(roundedRect: r, xRadius: 22, yRadius: 22).fill()
}

// 上半分のつや
NSGradient(colors: [NSColor(white: 1, alpha: 0.22), NSColor(white: 1, alpha: 0)],
           atLocations: [0, 1], colorSpace: .sRGB)!.draw(in: NSRect(x: 100, y: 512, width: 824, height: 412), angle: -90)
NSGraphicsContext.restoreGraphicsState()

// 縁の細い線（明るい背景でも輪郭が溶けないように）
NSColor(white: 0, alpha: 0.08).setStroke()
shape.lineWidth = 2
shape.stroke()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("→ \(out)")
