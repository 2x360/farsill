import CoreImage
import Foundation
import Vision

enum Analysis {
    static let size = CGSize(width: 384, height: 512)
    static let area = CGRect(origin: .zero, size: size)
    static let context = CIContext(options: [.cacheIntermediates: false])

    // Video output is rotated to portrait by the capture connection.
    static func scaled(_ image: CIImage) -> CGImage? {
        let crop = Framing.crop(image.extent.size).offsetBy(dx: image.extent.minX, dy: image.extent.minY)
        let k = size.width / crop.width
        let input = image.cropped(to: crop).transformed(
            by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        return context.createCGImage(input.transformed(by: CGAffineTransform(scaleX: k, y: k)), from: area)
    }

    static func pixels(_ image: CGImage) -> Luma? {
        let w = image.width
        let h = image.height
        var values = [UInt8](repeating: 0, count: w * h)
        let ok = values.withUnsafeMutableBytes { bytes -> Bool in
            guard
                let c = CGContext(
                    data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            c.draw(image, in: area)
            return true
        }
        return ok ? Luma(width: w, height: h, bytes: values) : nil
    }

    static func suggest(_ image: CGImage, minimum: CGFloat) -> [Suggestion] {
        guard let pixels = pixels(image) else { return [] }
        let faces = VNDetectFaceRectanglesRequest()
        let attention = VNGenerateAttentionBasedSaliencyImageRequest()
        let horizon = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([faces, attention, horizon])
        let subjects = attention.results?.first?.salientObjects?.map { $0.boundingBox.yFlipped } ?? []
        let people = faces.results?.map { $0.boundingBox.yFlipped } ?? []
        var line: CGFloat?
        // Vision gives roll, not height. Look for a long, near-horizontal tonal break.
        if let angle = horizon.results?.first?.angle, abs(angle) < 0.2 {
            var strongest = 0
            for y in stride(from: 100, to: 410, by: 3) {
                var count = 0
                for x in stride(from: 12, to: 372, by: 4) {
                    let row = y - Int(CGFloat(x - 192) * tan(angle))
                    if abs(pixels[x, row - 4] - pixels[x, row + 4]) > 16 { count += 1 }
                }
                if count > max(45, strongest) {
                    strongest = count
                    line = CGFloat(y) / 512
                }
            }
        }
        var choices = Composer.rank(pixels, faces: people, subjects: subjects, horizon: line, minimum: minimum)
        // Only run additional inference for close calls, with a latency budget.
        if let best = choices.first, choices.count > 1, best.frame.width < 0.8,
            best.score - choices[1].score < 0.12, ProcessInfo.processInfo.thermalState.rawValue < 2
        {
            let start = ProcessInfo.processInfo.systemUptime
            var scores = [Double]()
            for item in choices where best.score - item.score < 0.12 {
                guard ProcessInfo.processInfo.systemUptime - start < 0.35,
                    let crop = image.cropping(to: item.frame.inRect(area).integral)
                else { break }
                let request = VNCalculateImageAestheticsScoresRequest()
                try? VNImageRequestHandler(cgImage: crop, options: [:]).perform([request])
                guard let score = request.results?.first?.overallScore else { break }
                scores.append(Double(score))
            }
            if scores.count > 1 {
                for i in scores.indices { choices[i].score += scores[i] * 0.09 }
                choices.sort { $0.score > $1.score }
            }
        }
        return choices
    }
}
