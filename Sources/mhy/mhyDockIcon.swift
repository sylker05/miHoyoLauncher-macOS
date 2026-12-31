import AppKit

enum mhyDockIcon {
    static func make(from image: NSImage) -> NSImage {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }

        // One sixth of the native long edge on each side gives ~75% coverage without resampling.
        let longEdge = max(source.width, source.height)
        let padding = Int(ceil(CGFloat(longEdge) / 6))
        let side = longEdge + 2 * padding
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        canvas.clear(CGRect(x: 0, y: 0, width: side, height: side))
        canvas.draw(source, in: CGRect(x: (side - source.width) / 2, y: (side - source.height) / 2,
                                       width: source.width, height: source.height))
        guard let icon = canvas.makeImage() else { return image }
        let size = max(image.size.width, image.size.height)
        return NSImage(cgImage: icon, size: NSSize(width: size, height: size))
    }
}
