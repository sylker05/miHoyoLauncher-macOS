import Foundation
import ImageIO
import UniformTypeIdentifiers
import mhyStorage

/// Keep a single decoder off the main actor. NSImage's representations are not a
/// playback timeline, and pre-rendering the whole sequence can take gigabytes.
actor mhyWebPSequence {
    private let source: CGImageSource
    private let count: Int
    private var index = 0

    static func open(_ file: URL) async -> mhyWebPSequence? {
        guard !Task.isCancelled, file.pathExtension.lowercased() == "webp", mhyPaths.contains(file),
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize, size <= 64 * 1024 * 1024,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return mhyWebPSequence(data: data)
    }

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.webP.identifier,
              CGImageSourceGetCount(source) > 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
              let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
              (1...8192).contains(width), (1...8192).contains(height), width * height <= 16_777_216 else { return nil }
        self.source = source
        count = CGImageSourceGetCount(source)
    }

    func next() -> (image: CGImage, delay: Duration)? {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard !Task.isCancelled, let image = CGImageSourceCreateImageAtIndex(source, index, options) else { return nil }
        CGImageSourceRemoveCacheAtIndex(source, index)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let webP = properties?[kCGImagePropertyWebPDictionary as String] as? [String: Any]
        let interval = (webP?[kCGImagePropertyWebPUnclampedDelayTime as String] as? Double)
            ?? (webP?[kCGImagePropertyWebPDelayTime as String] as? Double) ?? 0.1
        index = (index + 1) % count
        return (image, .seconds(max(1.0 / 60, interval)))
    }
}
