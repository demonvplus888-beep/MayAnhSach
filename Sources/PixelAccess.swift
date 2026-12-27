import CoreVideo
import Foundation

/// Mở khung hình camera theo đúng định dạng gốc (8 bit hoặc 10 bit HDR), không đổi màu.
enum PixelAccess {
    static func size(_ p: CVPixelBuffer) -> (w: Int, h: Int) { (CVPixelBufferGetWidth(p), CVPixelBufferGetHeight(p)) }

    static func isTenBit(_ p: CVPixelBuffer) -> Bool {
        let f = CVPixelBufferGetPixelFormatType(p)
        return f == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || f == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    }

    private static func layers<T>(_ p: CVPixelBuffer, _ type: T.Type, step: Float) -> [Layer<T>]? {
        guard CVPixelBufferGetPlaneCount(p) == 2,
              let y = CVPixelBufferGetBaseAddressOfPlane(p, 0), let c = CVPixelBufferGetBaseAddressOfPlane(p, 1) else { return nil }
        let unit = MemoryLayout<T>.size
        let luma = Bitmap<T>(base: y.assumingMemoryBound(to: T.self),
                             width: CVPixelBufferGetWidthOfPlane(p, 0), height: CVPixelBufferGetHeightOfPlane(p, 0),
                             row: CVPixelBufferGetBytesPerRowOfPlane(p, 0) / unit, stride: 1, channels: 1, step: step)
        let chroma = Bitmap<T>(base: c.assumingMemoryBound(to: T.self),
                               width: CVPixelBufferGetWidthOfPlane(p, 1), height: CVPixelBufferGetHeightOfPlane(p, 1),
                               row: CVPixelBufferGetBytesPerRowOfPlane(p, 1) / unit, stride: 2, channels: 2, step: step)
        return [Layer(map: luma, scale: 1), Layer(map: chroma, scale: 2)]
    }

    /// Bù quầng tối trước, rồi vá các chấm. Trả về quầng vừa đo lại, nếu đo được.
    @discardableResult
    static func heal(_ p: CVPixelBuffer, flaws: Flaws, zoom: Double, memory: HealMemory? = nil,
                     haloMemory: HaloMemory? = nil, track: Bool = false) -> Halo? {
        guard !flaws.isEmpty else { return nil }
        CVPixelBufferLockBaseAddress(p, [])
        defer { CVPixelBufferUnlockBaseAddress(p, []) }
        let f = CVPixelBufferGetPixelFormatType(p)
        let full = f == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || f == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        func run<T>(_ l: [Layer<T>]?) -> Halo? {
            guard let l else { return nil }
            var seen: Halo?
            if let halo = flaws.halo, let region = YUVRegion(l, black: full ? 0 : 0.0625) {
                seen = HaloFixer.fix(region, halo: halo, zoom: zoom, memory: haloMemory, track: track)
            }
            Healer.healAll(flaws.spots, in: l, zoom: zoom, memory: memory)
            return seen
        }
        return isTenBit(p) ? run(layers(p, UInt16.self, step: 64)) : run(layers(p, UInt8.self, step: 1))
    }

    /// Toạ độ vào và ra: lệch so với tâm, chia cho cạnh dài, chưa nhân zoom.
    static func find(_ p: CVPixelBuffer, x: Double, y: Double, half: Double, zoom: Double) -> (x: Double, y: Double)? {
        CVPixelBufferLockBaseAddress(p, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
        func search<T>(_ l: [Layer<T>]?) -> (x: Double, y: Double)? {
            guard let map = l?.last?.map else { return nil }
            let long = Double(max(map.width, map.height)) * zoom
            let mx = Double(map.width) / 2, my = Double(map.height) / 2
            guard let f = Healer.locate(near: mx + x * long, my + y * long, half: half * long, in: map) else { return nil }
            return ((f.x + 0.5 - mx) / long, (f.y + 0.5 - my) / long)
        }
        return isTenBit(p) ? search(layers(p, UInt16.self, step: 64)) : search(layers(p, UInt8.self, step: 1))
    }
}
