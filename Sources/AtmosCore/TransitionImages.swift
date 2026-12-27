import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO

struct TransitionPhoto {
    let image: CIImage
    let colorSpace: CGColorSpace
}

struct TransitionImages {
    let folder: URL

    func removeUnused(keeping bookmarks: [Data]) {
        // ブックマークのパスには保管フォルダの親のシンボリックリンクが展開されている。
        guard let path = try? folder.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath,
            let names = try? FileManager.default.contentsOfDirectory(atPath: path)
        else { return }
        let used = Set(bookmarks.compactMap { URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: $0)?.path })
        for name in names where name.hasSuffix(".jpg") && UUID(uuidString: String(name.dropLast(4))) != nil {
            // unlink はフォルダを消さない。
            if !used.contains("\(path)/\(name)") { unlink("\(path)/\(name)") }
        }
    }

    func write(from previous: TransitionPhoto, to next: TransitionPhoto, makeBookmark: (URL) throws -> Data) throws -> [Data] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sameSize = previous.image.extent.size == next.image.extent.size
        let context = CIContext(options: [.workingColorSpace: next.colorSpace, .outputColorSpace: next.colorSpace])
        let dissolve = CIFilter.dissolveTransition()
        dissolve.inputImage = sameSize ? previous.image : fillFrame(previous.image)
        dissolve.targetImage = sameSize ? next.image : fillFrame(next.image)
        return try (1...9).map { step in
            dissolve.time = Float(step) / 10
            guard let image = dissolve.outputImage else { throw CocoaError(.fileWriteUnknown) }
            let url = folder.appending(path: UUID().uuidString + ".jpg", directoryHint: .notDirectory)
            try context.writeJPEGRepresentation(
                of: image, to: url, colorSpace: next.colorSpace,
                options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.95])
            return try makeBookmark(url)
        }
    }

    private func fillFrame(_ image: CIImage) -> CIImage {
        let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let extent = image.extent
        let scale = max(frame.width / extent.width, frame.height / extent.height)
        let transform = CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: frame.midX - extent.midX * scale, ty: frame.midY - extent.midY * scale)
        return image.clampedToExtent().transformed(by: transform).cropped(to: frame)
    }
}
