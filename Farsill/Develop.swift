import CoreImage
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum Look: String, CaseIterable {
    case original = "Natural"
    case inlet = "Inlet"
    case ember = "Ember"
    case basalt = "Basalt"
    case linen = "Linen"
}
enum Border: String, CaseIterable {
    case none = "None"
    case white = "White"
    case black = "Black"
    case print = "Print"
}
enum Adjustment: String, CaseIterable {
    case exposure, contrast, highlights, shadows, warmth, saturation, grain, vignette
    var range: ClosedRange<Double> { self == .grain || self == .vignette ? 0...1 : -1...1 }
}
struct Recipe: Equatable {
    var look: Look = .original
    var strength = 1.0
    var values: [Adjustment: Double] = [:]
    var frame: Border = .none
    subscript(_ key: Adjustment) -> Double {
        get { values[key] ?? 0 }
        set { if newValue == 0 { values.removeValue(forKey: key) } else { values[key] = newValue } }
    }
}

struct Imprint {
    var model = ""
    var details = ""
    init(_ source: CGImageSource) {
        guard let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return }
        let tiff = p[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        model = tiff?[kCGImagePropertyTIFFModel as String] as? String ?? ""
        guard let e = p[kCGImagePropertyExifDictionary as String] as? [String: Any] else { return }
        var fields = [String]()
        func number(_ key: CFString) -> Double? { (e[key as String] as? NSNumber)?.doubleValue }
        if let f = number(kCGImagePropertyExifFocalLenIn35mmFilm), f > 0 {
            fields.append(String(format: "%.0f mm", f))
        } else if let f = number(kCGImagePropertyExifFocalLength), f > 0 {
            fields.append(String(format: "%.1f mm", f))
        }
        if let a = number(kCGImagePropertyExifFNumber), a > 0 { fields.append(String(format: "ƒ/%.1f", a)) }
        if let t = number(kCGImagePropertyExifExposureTime), t > 0 {
            fields.append(t < 1 ? String(format: "1/%.0f s", 1 / t) : String(format: "%.1f s", t))
        }
        if let iso = (e[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first {
            fields.append("ISO \(iso)")
        }
        details = fields.joined(separator: "    ")
    }
}

struct Draft: Identifiable {
    let id = UUID()
    let data: Data
    let preview: CGImage
    let imprint: Imprint
    var edits = History(Recipe())
    var unsaved = true
    var latest: CGImage
    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1440,
                ] as CFDictionary)
        else { return nil }
        self.data = data
        imprint = Imprint(source)
        preview = image
        latest = image
    }
}

enum Darkroom {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let color = CGColorSpace(name: CGColorSpace.sRGB)!
    private static func develop(_ source: CIImage, _ r: Recipe, _ info: Imprint, small: Bool) -> CIImage {
        let crop = Framing.crop(source.extent.size).offsetBy(dx: source.extent.minX, dy: source.extent.minY)
        let k = floor(crop.width / 3)
        let area = CGRect(x: 0, y: 0, width: k * 3, height: k * 4)
        let base = source.transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY)).cropped(
            to: area)
        var image = base
        func tone(_ input: CIImage, _ contrast: Double, _ sat: Double, _ light: Double) -> CIImage {
            input.applyingFilter(
                "CIColorControls",
                parameters: [
                    kCIInputContrastKey: contrast, kCIInputSaturationKey: sat, kCIInputBrightnessKey: light,
                ])
        }
        func tint(_ input: CIImage, _ kelvin: Double) -> CIImage {
            input.applyingFilter(
                "CITemperatureAndTint",
                parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: kelvin, y: 0),
                ])
        }
        switch r.look {
        case .original: break
        case .inlet: image = tone(tint(image, 5400), 1.07, 0.84, 0.023)
        case .ember: image = tone(tint(image, 7950), 1.04, 1.13, 0.017)
        case .basalt: image = tone(image, 1.23, 0.68, -0.014)
        case .linen: image = tone(tint(image, 7100), 0.94, 0.73, 0.024)
        }
        if r.look != .original && r.strength < 1 {
            image = base.applyingFilter(
                "CIDissolveTransition",
                parameters: [
                    kCIInputTargetImageKey: image, kCIInputTimeKey: r.strength,
                ])
        }
        if r[.exposure] != 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: r[.exposure] * 2])
        }
        if r[.shadows] != 0 || r[.highlights] != 0 {
            image = image.applyingFilter(
                "CIHighlightShadowAdjust",
                parameters: [
                    "inputShadowAmount": r[.shadows] * 0.8, "inputHighlightAmount": 1 + r[.highlights] * 0.85,
                ])
        }
        if r[.warmth] != 0 { image = tint(image, 6500 + r[.warmth] * 2500) }
        image = tone(image, 1 + 0.42 * r[.contrast], 1 + r[.saturation], 0)
        if r[.vignette] > 0 {
            image = image.applyingFilter(
                "CIVignetteEffect",
                parameters: [
                    kCIInputCenterKey: CIVector(x: area.midX, y: area.midY),
                    kCIInputIntensityKey: r[.vignette] * 1.5, kCIInputRadiusKey: area.width * 0.43,
                ])
        }
        if r[.grain] > 0, let random = CIFilter(name: "CIRandomGenerator")?.outputImage {
            let scale = area.width / 720
            let amount = CGFloat(0.18 * r[.grain])
            let v = CIVector(x: amount, y: 0, z: 0, w: 0)
            let noise = random.transformed(by: CGAffineTransform(scaleX: scale, y: scale)).cropped(to: area)
                .applyingFilter(
                    "CIColorMatrix",
                    parameters: [
                        "inputRVector": v, "inputGVector": v, "inputBVector": v,
                        "inputBiasVector": CIVector(
                            x: 0.5 - amount / 2, y: 0.5 - amount / 2, z: 0.5 - amount / 2, w: 0),
                    ])
            image = noise.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        }
        image = image.cropped(to: area)
        if small || r.frame == .none { return image }
        let pad = (area.width * 0.026).rounded()
        let printFooter = r.frame == .print && (!info.model.isEmpty || !info.details.isEmpty)
        let foot = printFooter ? (area.width * 0.132).rounded() : pad
        let sheet = CGRect(x: 0, y: 0, width: area.width + pad * 2, height: area.height + pad + foot)
        let bg = CIImage(color: r.frame == .black ? .black : .white).cropped(to: sheet)
        var result = image.transformed(by: CGAffineTransform(translationX: pad, y: foot)).composited(over: bg)
        if printFooter {
            let size = CGSize(width: sheet.width, height: foot)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let strip = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                func line(_ text: String, _ font: UIFont, _ y: CGFloat) {
                    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
                    let length = (text as NSString).size(withAttributes: attrs)
                    (text as NSString).draw(
                        at: CGPoint(x: (size.width - length.width) / 2, y: y - length.height / 2),
                        withAttributes: attrs)
                }
                line(
                    info.model, .systemFont(ofSize: size.width * 0.031, weight: .semibold),
                    info.details.isEmpty ? foot / 2 : foot * 0.34)
                line(
                    info.details, .monospacedSystemFont(ofSize: size.width * 0.021, weight: .regular),
                    info.model.isEmpty ? foot / 2 : foot * 0.68)
            }
            if let footer = CIImage(image: strip) { result = footer.composited(over: result) }
        }
        return result.cropped(to: sheet)
    }
    static func preview(_ draft: Draft, _ recipe: Recipe, thumbnail: Bool = false) -> CGImage? {
        var input = CIImage(cgImage: draft.preview)
        if thumbnail { input = input.transformed(by: CGAffineTransform(scaleX: 0.18, y: 0.18)) }
        let image = develop(input, recipe, draft.imprint, small: thumbnail)
        return context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: color)
    }
    static func export(_ draft: Draft, _ recipe: Recipe) throws -> Data {
        guard let original = CIImage(data: draft.data, options: [.applyOrientationProperty: true]) else {
            throw Failure.render
        }
        let image = develop(original, recipe, draft.imprint, small: false)
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let encoded = context.jpegRepresentation(of: image, colorSpace: color, options: [quality: 0.96])
        else { throw Failure.render }
        return encoded
    }
    enum Failure: Error { case render }
}
