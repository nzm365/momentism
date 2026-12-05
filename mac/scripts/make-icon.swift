// アプリのアイコン（.iconset）を描く。Windows 版と同じ絵柄: 青い角丸の台座に白いヘッドホン。
//   swift scripts/make-icon.swift <出力先.iconset>
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func render(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let n = CGFloat(pixels)
    // macOS のアイコンの決まり: 1024 のうち 824 を台座に使い、まわりを空ける
    let plate = NSRect(x: n * 0.0977, y: n * 0.0977, width: n * 0.8046, height: n * 0.8046)
    let path = NSBezierPath(roundedRect: plate, xRadius: n * 0.18, yRadius: n * 0.18)
    NSGradient(starting: NSColor(srgbRed: 0x4F / 255, green: 0xC3 / 255, blue: 1, alpha: 1),
               ending: NSColor(srgbRed: 0x0F / 255, green: 0x6C / 255, blue: 0xD9 / 255, alpha: 1))!.draw(in: path, angle: -90)
    let config = NSImage.SymbolConfiguration(pointSize: n * 0.42, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    if let symbol = NSImage(systemSymbolName: "headphones", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let size = symbol.size
        symbol.draw(in: NSRect(x: (n - size.width) / 2, y: (n - size.height) / 2, width: size.width, height: size.height))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
    try render(points * scale).write(to: output.appendingPathComponent(name))
}
