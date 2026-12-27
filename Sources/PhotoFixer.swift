import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import Vision

enum PhotoFixer {
    static let context = CIContext(options: [.cacheIntermediates: false])

    struct Opened {
        let source: CGImageSource
        let image: CGImage
        var props: [CFString: Any]
    }

    /// Mở ảnh và xoá chấm trên điểm ảnh gốc của cảm biến.
    static func open(_ data: Data, flaws: Flaws, zoom: Double, ai: Bool = true, look: Look = Look()) -> Opened? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        if flaws.isEmpty { return Opened(source: source, image: tune(image, look), props: props) }
        let w = image.width, h = image.height
        var space = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        if space.model != .rgb || !space.supportsOutput { space = CGColorSpaceCreateDeviceRGB() }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let raw = ctx.data else { return nil }
        let map = Bitmap<UInt8>(base: raw.assumingMemoryBound(to: UInt8.self), width: w, height: h,
                                row: ctx.bytesPerRow, stride: 4, channels: 3)
        if let halo = flaws.halo { HaloFixer.fix(RGBRegion(m: map), halo: halo, zoom: zoom) }
        if ai {
            Inpainter.shared.healAll(flaws.spots, in: map, zoom: zoom)
        } else {
            Healer.healAll(flaws.spots, in: [Layer(map: map, scale: 1)], zoom: zoom)
        }
        guard let result = ctx.makeImage() else { return nil }
        return Opened(source: source, image: tune(result, look), props: props)
    }

    /// Nâng vùng tối và tăng nét nhẹ
    private static func tune(_ image: CGImage, _ look: Look) -> CGImage {
        if look.isEmpty { return image }
        var out = CIImage(cgImage: image)
        let area = out.extent
        if look.lift >= 0.02 {
            let f = CIFilter.highlightShadowAdjust()
            f.inputImage = out.clampedToExtent()
            f.radius = Float(area.width / 120)
            f.shadowAmount = Float(look.lift)
            f.highlightAmount = 1
            out = f.outputImage?.cropped(to: area) ?? out
        }
        if look.sharpen >= 0.02 {
            let f = CIFilter.unsharpMask()
            f.inputImage = out.clampedToExtent()
            f.radius = 1
            f.intensity = Float(look.sharpen)
            out = f.outputImage?.cropped(to: area) ?? out
        }
        return context.createCGImage(out, from: area, format: .RGBA8, colorSpace: image.colorSpace ?? CGColorSpaceCreateDeviceRGB()) ?? image
    }

    /// Ảnh thường: giữ EXIF, mã ghép Live Photo và bản đồ sáng HDR.
    static func fix(_ data: Data, flaws: Flaws, zoom: Double, look: Look = Look()) -> Data? {
        if flaws.isEmpty, look.isEmpty { return data }
        guard let o = open(data, flaws: flaws, zoom: zoom, look: look) else { return nil }
        return encode(o.image, props: o.props) { dest in
            var kinds: [CFString] = [kCGImageAuxiliaryDataTypeHDRGainMap]
            if #available(iOS 18.0, *) { kinds.append(kCGImageAuxiliaryDataTypeISOGainMap) }
            for kind in kinds {
                guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(o.source, 0, kind) as? [CFString: Any] else { continue }
                CGImageDestinationAddAuxiliaryDataInfo(dest, kind, cleanGainMap(info, flaws: flaws, zoom: zoom) as CFDictionary)
            }
        }
    }

    static func encode(_ image: CGImage, props: [CFString: Any], extra: (CGImageDestination) -> Void = { _ in }) -> Data? {
        var p = props
        p[kCGImageDestinationLossyCompressionQuality] = 0.93
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, p as CFDictionary)
        extra(dest)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Bản đồ sáng cũng có vết chấm, nên san phẳng chỗ đó theo viền.
    private static func cleanGainMap(_ info: [CFString: Any], flaws: Flaws, zoom: Double) -> [CFString: Any] {
        guard var bytes = info[kCGImageAuxiliaryDataInfoData] as? Data,
              let desc = info[kCGImageAuxiliaryDataInfoDataDescription] as? [String: Any],
              let w = desc["Width"] as? Int, let h = desc["Height"] as? Int,
              let row = desc["BytesPerRow"] as? Int, let format = desc["PixelFormat"] as? Int,
              format == Int(kCVPixelFormatType_OneComponent8), bytes.count >= row * h else { return info }
        for s in flaws.spots {
            let c = Healer.circle(s, width: w, height: h, zoom: zoom)
            guard c.x - c.r > 0, c.y - c.r > 0, c.x + c.r < w, c.y + c.r < h else { continue }
            let start = bytes.startIndex
            var total = 0
            for i in 0..<32 {
                let t = Double(i) * .pi / 16
                let x = c.x + Int((Double(c.r) * cos(t)).rounded()), y = c.y + Int((Double(c.r) * sin(t)).rounded())
                total += Int(bytes[start + y * row + x])
            }
            let fill = UInt8(total / 32)
            for y in -c.r...c.r {
                for x in -c.r...c.r where x * x + y * y < c.r * c.r {
                    bytes[start + (c.y + y) * row + c.x + x] = fill
                }
            }
        }
        if var halo = flaws.halo {
            halo.strength = 0
            bytes.withUnsafeMutableBytes { raw in
                guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                let map = Bitmap<UInt8>(base: p, width: w, height: h, row: row, stride: 1, channels: 1)
                HaloFixer.fix(GrayRegion(m: map), halo: halo, zoom: zoom, track: false)
            }
        }
        var out = info
        out[kCGImageAuxiliaryDataInfoData] = bytes
        return out
    }

    // MARK: Chân dung

    /// Tách chủ thể rồi làm mờ nền. Trả về nil khi không tìm thấy chủ thể.
    static func portrait(_ data: Data, flaws: Flaws, zoom: Double, strength: Double, look: Look = Look()) -> Data? {
        guard let o = open(data, flaws: flaws, zoom: zoom, look: look) else { return nil }
        let number = (o.props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: number) ?? .up
        let turned = CIImage(cgImage: o.image).oriented(orientation)
        let upright = turned.transformed(by: CGAffineTransform(translationX: -turned.extent.minX, y: -turned.extent.minY))
        let space = o.image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let flat = context.createCGImage(upright, from: upright.extent, format: .RGBA8, colorSpace: space) else { return nil }

        let handler = VNImageRequestHandler(cgImage: flat, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try? handler.perform([request])
        guard let found = request.results?.first, !found.allInstances.isEmpty,
              let buffer = try? found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler) else { return nil }

        let image = CIImage(cgImage: flat)
        let area = image.extent
        var mask = CIImage(cvPixelBuffer: buffer)
        mask = mask.transformed(by: CGAffineTransform(scaleX: area.width / mask.extent.width, y: area.height / mask.extent.height))
        let clear = CIImage(color: .clear).cropped(to: area)

        // Bỏ chủ thể ra trước khi làm mờ để màu của chủ thể không loang ra nền
        let cut = CIFilter.blendWithMask()
        cut.inputImage = clear
        cut.backgroundImage = image
        cut.maskImage = mask
        guard let hole = cut.outputImage else { return nil }
        let blur = CIFilter.discBlur()
        blur.inputImage = hole.clampedToExtent()
        blur.radius = Float(Double(max(area.width, area.height)) * 0.012 * strength)
        guard let soft = blur.outputImage?.cropped(to: area) else { return nil }
        let back = soft.unpremultiplyingAlpha().settingAlphaOne(in: area)

        let blend = CIFilter.blendWithMask()
        blend.inputImage = image
        blend.backgroundImage = back.composited(over: image)
        blend.maskImage = mask
        guard let output = blend.outputImage,
              let result = context.createCGImage(output, from: area, format: .RGBA8, colorSpace: space) else { return nil }
        var props = o.props
        props[kCGImagePropertyOrientation] = 1
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        return encode(result, props: props)
    }

    // MARK: Chụp đêm

    /// Căn các ảnh theo ảnh đầu rồi lấy trung bình để giảm nhiễu.
    static func night(_ shots: [Data], flaws: Flaws, zoom: Double) -> Data? {
        guard let head = shots.first, let first = open(head, flaws: flaws, zoom: zoom) else { return nil }
        let base = CIImage(cgImage: first.image)
        let area = base.extent
        guard let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3),
              let small = shrink(first.image) else { return nil }
        var stack = base
        var count = 1

        for data in shots.dropFirst() {
            autoreleasepool {
                guard let next = open(data, flaws: flaws, zoom: zoom, ai: false), let tiny = shrink(next.image) else { return }
                let request = VNTranslationalImageRegistrationRequest(targetedCGImage: tiny, options: [:])
                try? VNImageRequestHandler(cgImage: small, options: [:]).perform([request])
                guard let move = request.results?.first as? VNImageTranslationAlignmentObservation else { return }
                let t = move.alignmentTransform
                let dx = t.tx * 4, dy = t.ty * 4
                // Rung quá nhiều thì bỏ tấm này
                if abs(dx) > area.width * 0.06 || abs(dy) > area.height * 0.06 { return }
                let shifted = CIImage(cgImage: next.image).clampedToExtent()
                    .transformed(by: CGAffineTransform(translationX: dx, y: dy)).cropped(to: area)
                let mix = CIFilter.mix()
                mix.inputImage = steady(shifted, base: base, area: area)
                mix.backgroundImage = stack
                mix.amount = 1 / Float(count + 1)
                guard let merged = mix.outputImage,
                      let flat = context.createCGImage(merged, from: area, format: .RGBAh, colorSpace: linear) else { return }
                stack = CIImage(cgImage: flat)
                count += 1
            }
        }

        let tone = CIFilter.highlightShadowAdjust()
        tone.inputImage = stack.clampedToExtent()
        tone.shadowAmount = 0.35
        tone.highlightAmount = 0.8
        let space = first.image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let toned = tone.outputImage?.cropped(to: area),
              let result = context.createCGImage(toned, from: area, format: .RGBA8, colorSpace: space) else { return nil }
        return encode(result, props: first.props)
    }

    /// Chỗ nào khác hẳn ảnh đầu (người, xe đang chạy) thì giữ ảnh đầu để không bị bóng ma.
    private static func steady(_ image: CIImage, base: CIImage, area: CGRect) -> CIImage {
        let diff = CIFilter.colorAbsoluteDifference()
        diff.inputImage = image.applyingGaussianBlur(sigma: 6)
        diff.inputImage2 = base.clampedToExtent().applyingGaussianBlur(sigma: 6)
        let gain = CIFilter.colorMatrix()
        gain.inputImage = diff.outputImage
        let sum = CIVector(x: 6, y: 6, z: 6, w: 0)
        gain.rVector = sum
        gain.gVector = sum
        gain.bVector = sum
        gain.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        gain.biasVector = CIVector(x: -0.5, y: -0.5, z: -0.5, w: 1)
        let limit = CIFilter.colorClamp()
        limit.inputImage = gain.outputImage
        let blend = CIFilter.blendWithMask()
        blend.inputImage = base
        blend.backgroundImage = image
        blend.maskImage = limit.outputImage?.cropped(to: area)
        return blend.outputImage?.cropped(to: area) ?? image
    }

    private static func shrink(_ image: CGImage) -> CGImage? {
        let w = image.width / 4, h = image.height / 4
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    static func thumbnail(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 200
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}
