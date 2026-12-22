// Writes an .iconset folder: run by build.sh together with Sources/Freeport/Logo.swift.
import AppKit

@main struct IconTool {
    static func main() throws {
        let folder = URL(filePath: CommandLine.arguments[1])
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                Logo.drawAppIcon(in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
            }
        }
    }
}
