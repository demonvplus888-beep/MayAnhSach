import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia
import CoreVideo
import Foundation

/// Đổ bộ lọc màu lên khung hình bằng GPU. Giữ nguyên 8 bit hay 10 bit HDR, giữ nhãn màu và thời gian.
final class StyleRenderer {
    // Tắt quản lý màu: làm việc thẳng trên tín hiệu, để màu xem trước và màu lưu giống hệt nhau
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false, .name: "style"])
    private var pool: CVPixelBufferPool?
    private var shape: [Int] = []
    private var cube = Data()
    private var cubeKey = ""
    private(set) var failures = 0

    static func data(_ s: Style, hlg: Bool, amount: Double) -> Data { s.cube(hlg: hlg, amount: Float(amount)).withUnsafeBytes { Data($0) } }

    private static let small = CIContext(options: [.cacheIntermediates: false, .name: "tiny"])

    /// Bản bé xíu đã làm mờ của khung hình
    static func tiny(_ p: CVPixelBuffer) -> CGImage? {
        let k = 64 / CGFloat(max(CVPixelBufferGetWidth(p), CVPixelBufferGetHeight(p)))
        let image = CIImage(cvPixelBuffer: p).transformed(by: CGAffineTransform(scaleX: k, y: k))
        let area = image.extent.integral
        let soft = image.clampedToExtent().applyingGaussianBlur(sigma: 1.6).cropped(to: area)
        return small.createCGImage(soft, from: area, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    private func target(like p: CVPixelBuffer) -> CVPixelBuffer? {
        let now = [CVPixelBufferGetWidth(p), CVPixelBufferGetHeight(p), Int(CVPixelBufferGetPixelFormatType(p))]
        if now != shape || pool == nil {
            shape = now
            pool = nil
            CVPixelBufferPoolCreate(kCFAllocatorDefault, [kCVPixelBufferPoolMinimumBufferCountKey: 4] as CFDictionary, [
                kCVPixelBufferWidthKey: now[0], kCVPixelBufferHeightKey: now[1], kCVPixelBufferPixelFormatTypeKey: now[2],
                kCVPixelBufferIOSurfacePropertiesKey: [String: Any](), kCVPixelBufferMetalCompatibilityKey: true
            ] as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        return out
    }

    func apply(_ p: CVPixelBuffer, style: Style, amount: Double) -> CVPixelBuffer? {
        guard let out = target(like: p) else { failures += 1; return nil }
        CVBufferPropagateAttachments(p, out)
        let hlg = PixelAccess.isTenBit(p), key = "\(style.rawValue) \(Int(amount * 50)) \(hlg)"
        if key != cubeKey { cube = Self.data(style, hlg: hlg, amount: amount); cubeKey = key }
        let f = CIFilter.colorCube()
        f.inputImage = CIImage(cvPixelBuffer: p, options: [.colorSpace: NSNull()])
        f.cubeDimension = Float(Style.size)
        f.cubeData = cube
        guard let image = f.outputImage else { failures += 1; return nil }
        let to = CIRenderDestination(pixelBuffer: out)
        to.colorSpace = nil
        do {
            _ = try context.startTask(toRender: image, from: image.extent, to: to, at: .zero).waitUntilCompleted()
            return out
        } catch {
            failures += 1
            return nil
        }
    }

    /// Bản mới của khung hình, cùng thời điểm. Hỏng thì trả về khung cũ để không mất hình.
    func apply(_ s: CMSampleBuffer, style: Style, amount: Double) -> CMSampleBuffer {
        guard style != .none, amount > 0.01, let p = CMSampleBufferGetImageBuffer(s), let q = apply(p, style: style, amount: amount) else { return s }
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: q, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo()
        CMSampleBufferGetSampleTimingInfo(s, at: 0, timingInfoOut: &timing)
        var out: CMSampleBuffer?
        guard let format else { return s }
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: q, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &out)
        return out ?? s
    }
}
