// make-icon.swift —— 用 Core Graphics 绘制 VibeCleaner 的图标，输出 AppIcon.icns 和 AppIcon.png
// 只依赖系统框架和 macOS 自带的 iconutil，无需 Xcode。
//
// 用法:
//   swiftc -O make-icon.swift -o make-icon && ./make-icon [输出目录]
//
// 画布 1024×1024，坐标系与 SVG 相同（原点在左上角，y 向下）。
// 想改图标：直接改下面 drawIcon 里的颜色和路径，重新运行即可。

import Foundation
import CoreGraphics
import ImageIO

// MARK: - 小工具

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    return CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                   green: CGFloat((hex >> 8) & 0xFF) / 255,
                   blue: CGFloat(hex & 0xFF) / 255,
                   alpha: alpha)
}

func makeGradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    let space = CGColorSpaceCreateDeviceRGB()
    let colors = stops.map { $0.1 } as CFArray
    let locations = stops.map { $0.0 }
    return CGGradient(colorsSpace: space, colors: colors, locations: locations)!
}

func roundedRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    return CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                  cornerWidth: r, cornerHeight: r, transform: nil)
}

/// 四角星：中心 (cx, cy)，半宽 w、半高 h；p/q/r/t 控制“腰”的收紧程度
func sparkle(cx: CGFloat, cy: CGFloat, w: CGFloat, h: CGFloat,
             p: CGFloat, q: CGFloat, r: CGFloat, t: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: cx, y: cy - h))
    path.addCurve(to: CGPoint(x: cx + w, y: cy),
                  control1: CGPoint(x: cx + p, y: cy - q), control2: CGPoint(x: cx + r, y: cy - t))
    path.addCurve(to: CGPoint(x: cx, y: cy + h),
                  control1: CGPoint(x: cx + r, y: cy + t), control2: CGPoint(x: cx + p, y: cy + q))
    path.addCurve(to: CGPoint(x: cx - w, y: cy),
                  control1: CGPoint(x: cx - p, y: cy + q), control2: CGPoint(x: cx - r, y: cy + t))
    path.addCurve(to: CGPoint(x: cx, y: cy - h),
                  control1: CGPoint(x: cx - r, y: cy - t), control2: CGPoint(x: cx - p, y: cy - q))
    path.closeSubpath()
    return path
}

func fillEllipse(_ c: CGContext, cx: CGFloat, cy: CGFloat, r: CGFloat, color: CGColor) {
    c.setFillColor(color)
    c.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
}

// MARK: - 绘制图标

func drawIcon(_ c: CGContext, pixels: Int) {
    let s = CGFloat(pixels) / 1024
    c.saveGState()
    // 之后一律使用 1024×1024、y 向下的坐标
    c.translateBy(x: 0, y: CGFloat(pixels))
    c.scaleBy(x: s, y: -s)

    // 1. 背景圆角方块（带投影）
    let shape = roundedRect(100, 100, 824, 824, 184)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -14 * s), blur: 28 * s, color: rgb(0x0A1650, 0.35))
    c.setFillColor(rgb(0x2A8EF2))
    c.addPath(shape)
    c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(shape)
    c.clip()
    // 渐变：青绿 → 蓝 → 靛紫
    c.drawLinearGradient(makeGradient([(0, rgb(0x46E0C8)), (0.5, rgb(0x2A8EF2)), (1, rgb(0x4B3FD8))]),
                         start: CGPoint(x: 100 + 0.1 * 824, y: 100),
                         end: CGPoint(x: 100 + 0.9 * 824, y: 924), options: [])
    // 顶部高光
    c.saveGState()
    c.clip(to: CGRect(x: 100, y: 100, width: 824, height: 420))
    c.drawLinearGradient(makeGradient([(0, rgb(0xFFFFFF, 0.32)), (0.55, rgb(0xFFFFFF, 0)), (1, rgb(0xFFFFFF, 0))]),
                         start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 520), options: [])
    c.restoreGState()
    // 扫过的两道弧线
    c.setLineCap(.round)
    c.setStrokeColor(rgb(0xFFFFFF, 0.16))
    c.setLineWidth(34)
    c.move(to: CGPoint(x: 200, y: 760))
    c.addQuadCurve(to: CGPoint(x: 800, y: 700), control: CGPoint(x: 470, y: 880))
    c.strokePath()
    c.setStrokeColor(rgb(0xFFFFFF, 0.09))
    c.setLineWidth(22)
    c.move(to: CGPoint(x: 250, y: 820))
    c.addQuadCurve(to: CGPoint(x: 830, y: 770), control: CGPoint(x: 500, y: 920))
    c.strokePath()
    c.restoreGState()

    // 2. 扫帚（整体旋转 38°，整体投影）
    c.saveGState()
    c.translateBy(x: 512, y: 520)
    c.rotate(by: 38 * CGFloat.pi / 180)
    c.translateBy(x: -512, y: -520)
    c.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 18 * s, color: rgb(0x0A1650, 0.35))
    c.beginTransparencyLayer(auxiliaryInfo: nil)

    // 扫帚杆
    c.saveGState()
    c.addPath(roundedRect(494, 170, 36, 330, 18))
    c.clip()
    c.drawLinearGradient(makeGradient([(0, rgb(0xFFFFFF)), (1, rgb(0xCFE0FF))]),
                         start: CGPoint(x: 494, y: 0), end: CGPoint(x: 530, y: 0), options: [])
    c.restoreGState()
    fillEllipse(c, cx: 512, cy: 196, r: 9, color: rgb(0x2A8EF2, 0.55))

    // 帚头：底端带弧度
    let bristles = CGMutablePath()
    bristles.move(to: CGPoint(x: 436, y: 520))
    bristles.addLine(to: CGPoint(x: 588, y: 520))
    bristles.addLine(to: CGPoint(x: 664, y: 782))
    bristles.addQuadCurve(to: CGPoint(x: 650, y: 807), control: CGPoint(x: 666, y: 802))
    bristles.addQuadCurve(to: CGPoint(x: 374, y: 807), control: CGPoint(x: 512, y: 862))
    bristles.addQuadCurve(to: CGPoint(x: 360, y: 782), control: CGPoint(x: 358, y: 802))
    bristles.closeSubpath()
    c.saveGState()
    c.addPath(bristles)
    c.clip()
    c.drawLinearGradient(makeGradient([(0, rgb(0xFFE389)), (1, rgb(0xFFAE2B))]),
                         start: CGPoint(x: 0, y: 520), end: CGPoint(x: 0, y: 835), options: [])
    c.restoreGState()

    // 帚毛纹理
    c.setLineCap(.round)
    c.setStrokeColor(rgb(0xE58F12, 0.45))
    c.setLineWidth(7)
    let strands: [(CGFloat, CGFloat)] = [(452, 430), (482, 470), (512, 512), (542, 554), (572, 594)]
    let ends: [CGFloat] = [818, 826, 828, 826, 818]
    for (i, st) in strands.enumerated() {
        c.move(to: CGPoint(x: st.0, y: 620))
        c.addLine(to: CGPoint(x: st.1, y: ends[i]))
        c.strokePath()
    }

    // 箍
    c.setFillColor(rgb(0x1C3FB0))
    c.addPath(roundedRect(420, 486, 184, 64, 20))
    c.fillPath()
    c.setFillColor(rgb(0xFFFFFF, 0.22))
    c.addPath(roundedRect(420, 486, 184, 22, 11))
    c.fillPath()
    c.setFillColor(rgb(0xE58F12, 0.5))
    c.addPath(roundedRect(420, 600, 184, 16, 8))
    c.fillPath()

    c.endTransparencyLayer()
    c.restoreGState()

    // 3. 星光与灰尘
    c.setFillColor(rgb(0xFFFFFF))
    c.addPath(sparkle(cx: 290, cy: 312, w: 62, h: 62, p: 6, q: 16, r: 16, t: 6))
    c.fillPath()
    c.setFillColor(rgb(0xFFFFFF, 0.95))
    c.addPath(sparkle(cx: 728, cy: 265, w: 32, h: 33, p: 3, q: 9, r: 8, t: 3))
    c.fillPath()
    c.setFillColor(rgb(0xFFFFFF, 0.85))
    c.addPath(sparkle(cx: 770, cy: 553, w: 32, h: 33, p: 3, q: 9, r: 8, t: 3))
    c.fillPath()
    fillEllipse(c, cx: 690, cy: 430, r: 9, color: rgb(0xFFFFFF, 0.55))
    fillEllipse(c, cx: 236, cy: 560, r: 8, color: rgb(0xFFFFFF, 0.5))
    fillEllipse(c, cx: 780, cy: 690, r: 11, color: rgb(0xFFFFFF, 0.4))
    fillEllipse(c, cx: 300, cy: 700, r: 7, color: rgb(0xFFFFFF, 0.4))

    c.restoreGState()
}

// MARK: - 输出 PNG / iconset / icns

func writePNG(pixels: Int, to url: URL) -> Bool {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
    ctx.setAllowsAntialiasing(true)
    ctx.interpolationQuality = .high
    drawIcon(ctx, pixels: pixels)
    guard let image = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest)
}

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let iconset = outDir.appendingPathComponent("AppIcon.iconset")
let fm = FileManager.default
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

let files: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]
for (name, px) in files {
    if !writePNG(pixels: px, to: iconset.appendingPathComponent(name)) {
        print("写入 \(name) 失败")
        exit(1)
    }
}
_ = writePNG(pixels: 1024, to: outDir.appendingPathComponent("AppIcon.png"))

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", outDir.appendingPathComponent("AppIcon.icns").path]
try task.run()
task.waitUntilExit()
try? fm.removeItem(at: iconset)
if task.terminationStatus != 0 {
    print("iconutil 失败")
    exit(1)
}
print("已生成 \(outDir.appendingPathComponent("AppIcon.icns").path)")
