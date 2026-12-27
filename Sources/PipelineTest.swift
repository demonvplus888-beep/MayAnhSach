import AVFoundation
import CoreVideo
import UIKit

/// Chạy thử trọn đường xử lý ảnh và video bằng dữ liệu giả có chấm tím.
enum PipelineTest {
    private static let spot = Spot(x: -0.073, y: -0.219)
    static let flaws = Flaws(spots: [spot], halo: Halo(x: -0.079, y: -0.2115))
    private static let w = 2016, h = 1512

    static func run() async -> [CheckLine] {
        var out: [CheckLine] = []
        func add(_ ok: Bool, _ text: String) { out.append(CheckLine(ok: ok, text: text)) }

        if let heic = photo(shift: 0) {
            add(purple(heic), "Ảnh thử có chấm tím")
            let fixed = PhotoFixer.fix(heic, flaws: flaws, zoom: 1)
            add(fixed.map { !purple($0) } ?? false, "Ảnh: đã xoá chấm, lưu HEIC")
            add(fixed.flatMap(orientation) == 6, "Ảnh: giữ đúng chiều xoay")
            if let fixed {
                let e = await wait { Library.save(photo: fixed, movie: nil, done: $0) }
                add(e == nil, "Lưu ảnh vào thư viện" + (e.map { ": " + $0.text } ?? ""))
            }
            let burst = (0..<4).compactMap { photo(shift: $0 * 3) }
            let night = PhotoFixer.night(burst, flaws: flaws, zoom: 1)
            add(night.map { !purple($0) } ?? false, "Chụp đêm: ghép \(burst.count) tấm")
        } else {
            add(false, "Không tạo được ảnh thử")
        }

        for (hdr, slow, name) in [(false, 1, "Video HD"), (true, 1, "Video HDR 10 bit"), (false, 4, "Quay chậm")] {
            let made = await movie(hdr: hdr, slow: slow)
            add(made != nil, "\(name): ghi được file")
            if let made, !hdr, slow == 1 {
                let clean = await LiveFixer.fix(made, flaws: flaws, zoom: 1)
                add(clean != nil, "Đoạn phim Live Photo: xử lý được")
                if let clean, clean != made { try? FileManager.default.removeItem(at: clean) }
            }
            if let made {
                let e = await wait { Library.save(video: made, done: $0) }
                add(e == nil, "\(name): lưu vào thư viện" + (e.map { ": " + $0.text } ?? ""))
            }
            if let made { try? FileManager.default.removeItem(at: made) }
        }
        return out
    }

    private static func wait(_ f: @escaping (@escaping (Library.Problem?) -> Void) -> Void) async -> Library.Problem? {
        await withCheckedContinuation { c in f { c.resume(returning: $0) } }
    }

    static func photo(shift: Int) -> Data? {
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let raw = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let c = Healer.circle(spot, width: w, height: h, zoom: 1)
        for y in 0..<h {
            for x in 0..<w {
                let o = y * ctx.bytesPerRow + x * 4
                let dot = (x - c.x) * (x - c.x) + (y - c.y) * (y - c.y) < c.r * c.r / 3
                let v = ((x + shift) / 90 + y / 90) % 2 == 0 ? 0 : 22
                raw[o] = dot ? 138 : UInt8(190 + v)
                raw[o + 1] = dot ? 31 : UInt8(178 + v)
                raw[o + 2] = dot ? 150 : UInt8(140 + v)
                raw[o + 3] = 255
            }
        }
        return ctx.makeImage().flatMap { PhotoFixer.encode($0, props: [kCGImagePropertyOrientation: 6]) }
    }

    private static func orientation(_ data: Data) -> Int? {
        PhotoFixer.open(data, flaws: Flaws(), zoom: 1)?.props[kCGImagePropertyOrientation] as? Int
    }

    private static func purple(_ data: Data) -> Bool {
        guard let image = PhotoFixer.open(data, flaws: Flaws(), zoom: 1)?.image,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return true }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let raw = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return true }
        let c = Healer.circle(spot, width: w, height: h, zoom: 1)
        let o = c.y * ctx.bytesPerRow + c.x * 4
        return Int(raw[o + 2]) > Int(raw[o + 1]) + 15
    }

    static func demoFrame(wide: Bool) -> CMSampleBuffer? {
        let w = 1920, h = wide ? 1080 : 1440
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                            [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary, &made)
        guard let pixels = made else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        if let y = CVPixelBufferGetBaseAddressOfPlane(pixels, 0)?.assumingMemoryBound(to: UInt8.self),
           let c = CVPixelBufferGetBaseAddressOfPlane(pixels, 1)?.assumingMemoryBound(to: UInt8.self) {
            let yr = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0), cr = CVPixelBufferGetBytesPerRowOfPlane(pixels, 1)
            for j in 0..<h { for i in 0..<w { y[j * yr + i] = UInt8(70 + i * 110 / w + ((i / 120 + j / 120) % 2) * 25) } }
            for j in 0..<h / 2 { for i in 0..<w / 2 { c[j * cr + i * 2] = UInt8(90 + i * 60 / w); c[j * cr + i * 2 + 1] = UInt8(120 + j * 60 / h) } }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixels, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var buffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixels, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &buffer)
        return buffer
    }

    static func pixels(_ width: Int, _ height: Int, hdr: Bool, level: Int32) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                            hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary, &made)
        guard let p = made else { return nil }
        CVPixelBufferLockBaseAddress(p, [])
        for plane in 0..<2 {
            if let b = CVPixelBufferGetBaseAddressOfPlane(p, plane) {
                memset(b, level, CVPixelBufferGetBytesPerRowOfPlane(p, plane) * CVPixelBufferGetHeightOfPlane(p, plane))
            }
        }
        CVPixelBufferUnlockBaseAddress(p, [])
        return p
    }

    static func sample(_ pixels: CVPixelBuffer, index: Int, rate: Int) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixels, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)),
                                        presentationTimeStamp: CMTime(value: Int64(index), timescale: CMTimeScale(rate)),
                                        decodeTimeStamp: .invalid)
        var buffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixels, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &buffer)
        return buffer
    }

    /// Tiếng 440 Hz, một kênh 48 kHz, dài bằng một khung hình 30 fps
    static func tone(index: Int) -> CMSampleBuffer? {
        let n = 1600
        let wave = (0..<n).map { Int16(8000 * sin(Double(index * n + $0) * 2 * .pi * 440 / 48000)) }
        var info = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
                                               mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &info, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 2, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: n * 2,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let format, let block else { return nil }
        wave.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: n * 2) }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format,
                                                             sampleCount: n, presentationTimeStamp: CMTime(value: Int64(index * n), timescale: 48000),
                                                             packetDescriptions: nil, sampleBufferOut: &buffer)
        return buffer
    }

    static func movie(hdr: Bool, slow: Int, to url: URL? = nil, frames: Int = 20) async -> URL? {
        let width = 1920, height = 1080
        let to = url ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        guard let recorder = try? Recorder(url: to, width: width, height: height, angle: 90, fps: 30 * slow, slow: slow,
                                           hdr: hdr, prores: false, sound: false) else { return nil }
        let memory = HealMemory()
        for i in 0..<frames {
            guard let p = pixels(width, height, hdr: hdr, level: 120) else { return nil }
            PixelAccess.heal(p, flaws: flaws, zoom: 1, memory: memory)
            if let b = sample(p, index: i, rate: 30 * slow) { recorder.appendVideo(b) }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in recorder.finish { c.resume(returning: $0) } }
        guard ok, let tracks = try? await AVURLAsset(url: to).load(.tracks), !tracks.isEmpty else { return nil }
        return to
    }
}
