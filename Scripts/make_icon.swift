// Draws Assets/AppIcon.icns: a Q whose tail is the square that ends a proof. Run it from the project folder: swift Scripts/make_icon.swift [preview.png]
import AppKit

func draw(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    let cg = context.cgContext
    cg.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    func colour(_ hex: Int) -> NSColor { NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1) }

    // The tile takes up as much of the canvas as Apple's own icons do.
    let tile = NSBezierPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -10 * CGFloat(pixels) / 1024), blur: 24 * CGFloat(pixels) / 1024, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    colour(0x1B1F29).setFill()
    tile.fill()
    cg.restoreGState()
    NSGradient(starting: colour(0x262B36), ending: colour(0x12151C))!.draw(in: tile, angle: -90)

    cg.beginTransparencyLayer(auxiliaryInfo: nil)
    // Ring and square together are centred on the tile.
    let ring = NSBezierPath(ovalIn: CGRect(x: 292, y: 316, width: 416, height: 416))
    ring.lineWidth = 96
    colour(0xF4F6FA).setStroke()
    ring.stroke()

    // A gap cut out of the ring keeps the square apart from it.
    let square = CGRect(x: 616, y: 244, width: 164, height: 164)
    context.compositingOperation = .clear
    square.insetBy(dx: -38, dy: -38).fill(using: .clear)
    context.compositingOperation = .sourceOver
    colour(0x72D391).setFill()
    NSBezierPath(roundedRect: square, xRadius: 10, yRadius: 10).fill()
    cg.endTransparencyLayer()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

let files = FileManager.default
let set = files.temporaryDirectory.appending(path: "quod-\(UUID().uuidString).iconset")
try files.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appending(path: "icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appending(path: "icon_\(size)x\(size)@2x.png"))
}
if CommandLine.arguments.count > 1 { try draw(1024).write(to: URL(fileURLWithPath: CommandLine.arguments[1])) }
try files.createDirectory(atPath: "Assets", withIntermediateDirectories: true)
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", "Assets/AppIcon.icns"]
try tool.run()
tool.waitUntilExit()
try files.removeItem(at: set)
exit(tool.terminationStatus)
