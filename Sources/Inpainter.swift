import CoreML
import CoreVideo
import Foundation

/// Xoá chấm trên ảnh bằng mô hình LaMa (Apache-2.0, github.com/advimman/lama), chạy ngay trên máy.
final class Inpainter {
    static let shared = Inpainter()
    private let side = 256
    private let lock = NSLock()
    private lazy var model: MLModel? = {
        guard let url = Bundle.main.url(forResource: "LaMa", withExtension: "mlmodelc") else { return nil }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndGPU
        return try? MLModel(contentsOf: url, configuration: config)
    }()

    /// Ảnh RGB. Chấm nào AI không xử lý được thì vá nhanh.
    func healAll(_ spots: [Spot], in map: Bitmap<UInt8>, zoom: Double) {
        let all = spots.map { Healer.circle($0, width: map.width, height: map.height, zoom: zoom) }
        for (i, c) in all.enumerated() {
            if c.x < 0 || c.y < 0 || c.x >= map.width || c.y >= map.height { continue }
            if !heal(c, all: all, in: map) { Healer.healAll([spots[i]], in: [Layer(map: map, scale: 1)], zoom: zoom) }
        }
    }

    /// Thử trên ảnh giả, trả về số giây nếu chấm biến mất.
    func selfTest() -> Double? {
        let w = 512, h = 512
        let data = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h * 4)
        defer { data.deallocate() }
        let map = Bitmap<UInt8>(base: data, width: w, height: h, row: w * 4, stride: 4, channels: 3)
        let c = Circle2(x: 256, y: 256, r: 30)
        for y in 0..<h {
            for x in 0..<w {
                let dot = hypot(Double(x - c.x), Double(y - c.y)) < 24
                map.set(x, y, 0, dot ? 138 : 200)
                map.set(x, y, 1, dot ? 31 : Float(150 + y / 16))
                map.set(x, y, 2, dot ? 150 : 90)
                data[(y * w + x) * 4 + 3] = 255
            }
        }
        _ = model   // không tính thời gian nạp mô hình
        let start = Date()
        guard heal(c, all: [c], in: map) else { return nil }
        let seconds = Date().timeIntervalSince(start)
        let good = abs(map.at(256, 256, 0) - 200) < 25 && abs(map.at(256, 256, 1) - 166) < 25 && abs(map.at(256, 256, 2) - 90) < 25
        return good ? seconds : nil
    }

    /// Trả về false nếu mô hình không chạy được, khi đó dùng cách vá nhanh.
    func heal(_ c: Circle2, all: [Circle2], in map: Bitmap<UInt8>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let model else { return false }
        let crop = min(max(side, c.r * 6), min(map.width, map.height))
        let x0 = min(max(0, c.x - crop / 2), map.width - crop)
        let y0 = min(max(0, c.y - crop / 2), map.height - crop)
        guard let image = buffer(kCVPixelFormatType_32BGRA), let mask = buffer(kCVPixelFormatType_OneComponent8) else { return false }

        CVPixelBufferLockBaseAddress(image, [])
        CVPixelBufferLockBaseAddress(mask, [])
        if let ip = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self),
           let mp = CVPixelBufferGetBaseAddress(mask)?.assumingMemoryBound(to: UInt8.self) {
            let ir = CVPixelBufferGetBytesPerRow(image), mr = CVPixelBufferGetBytesPerRow(mask)
            let k = Float(crop) / Float(side)
            for y in 0..<side {
                for x in 0..<side {
                    let sx = Float(x0) + (Float(x) + 0.5) * k - 0.5
                    let sy = Float(y0) + (Float(y) + 0.5) * k - 0.5
                    let o = y * ir + x * 4
                    ip[o] = byte(sample(map, sx, sy, 2))
                    ip[o + 1] = byte(sample(map, sx, sy, 1))
                    ip[o + 2] = byte(sample(map, sx, sy, 0))
                    ip[o + 3] = 255
                    let covered = all.contains { hypot(sx - Float($0.x), sy - Float($0.y)) <= Float($0.r) }
                    mp[y * mr + x] = covered ? 255 : 0
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(mask, [])
        CVPixelBufferUnlockBaseAddress(image, [])

        guard let input = try? MLDictionaryFeatureProvider(dictionary: [
                "image": MLFeatureValue(pixelBuffer: image), "mask": MLFeatureValue(pixelBuffer: mask)]),
              let result = try? model.prediction(from: input),
              let output = result.featureValue(for: "output")?.imageBufferValue,
              CVPixelBufferGetPixelFormatType(output) == kCVPixelFormatType_32BGRA else { return false }

        CVPixelBufferLockBaseAddress(output, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
        guard let raw = CVPixelBufferGetBaseAddress(output) else { return false }
        let filled = Bitmap<UInt8>(base: raw.assumingMemoryBound(to: UInt8.self), width: side, height: side,
                                   row: CVPixelBufferGetBytesPerRow(output), stride: 4, channels: 3)
        let back = Float(side) / Float(crop)
        Healer.paste(c, in: map) { x, y, channel in
            self.sample(filled, (Float(x - x0) + 0.5) * back - 0.5, (Float(y - y0) + 0.5) * back - 0.5, 2 - channel) // kết quả là BGRA
        }
        return true
    }

    private func buffer(_ format: OSType) -> CVPixelBuffer? {
        var out: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, side, side, format, attrs, &out)
        return out
    }

    private func byte(_ v: Float) -> UInt8 { UInt8(min(255, max(0, v.rounded()))) }

    private func sample(_ m: Bitmap<UInt8>, _ x: Float, _ y: Float, _ c: Int) -> Float {
        let fx = x.rounded(.down), fy = y.rounded(.down)
        let ix = Int(fx), iy = Int(fy)
        let ax = x - fx, ay = y - fy
        let top = m.at(ix, iy, c) * (1 - ax) + m.at(ix + 1, iy, c) * ax
        let bottom = m.at(ix, iy + 1, c) * (1 - ax) + m.at(ix + 1, iy + 1, c) * ax
        return top * (1 - ay) + bottom * ay
    }
}
