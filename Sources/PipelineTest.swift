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

        out += styles() + ghosts()
        out.append(await earlySound())
        let caught = MASAttempt { NSException(name: .genericException, reason: "thử", userInfo: nil).raise() }
        out.append(CheckLine(ok: caught == "thử" && MASAttempt {} == nil, text: "Hệ thống từ chối cài đặt thì app không văng"))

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

    /// Tiếng tới trước hình 1 giây (do chống rung giữ hình lại) thì vẫn không được mất tiếng đoạn đầu
    private static func earlySound() async -> CheckLine {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        guard let r = try? Recorder(url: url, width: 1280, height: 720, angle: 90, fps: 30, slow: 1, hdr: false, prores: false, sound: true) else {
            return CheckLine(ok: false, text: "Tiếng tới trước hình: không tạo được bộ ghi")
        }
        for i in 0..<75 {
            if let a = tone(index: i) { r.appendAudio(a) }
            if i >= 30, let p = pixels(1280, 720, hdr: false, level: 90), let b = sample(p, index: i - 30, rate: 30) { r.appendVideo(b) }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        _ = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in r.finish { c.resume(returning: $0) } }
        let range = try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio).first?.load(.timeRange)
        try? FileManager.default.removeItem(at: url)
        let start = range?.start.seconds ?? 9, length = range?.duration.seconds ?? 0
        return CheckLine(ok: start < 0.1 && length > 2, text: "Tiếng tới trước hình: tiếng bắt đầu ở \(String(format: "%.2f", start)) giây, dài \(String(format: "%.1f", length)) giây")
    }

    /// Đổ bộ lọc bằng GPU rồi so từng ô màu với công thức
    private static func styles() -> [CheckLine] {
        var out: [CheckLine] = []
        let renderer = StyleRenderer()
        let tiles: [SIMD3<Float>] = [SIMD3(0.2, 0.2, 0.2), SIMD3(0.55, 0.35, 0.3), SIMD3(0.3, 0.5, 0.35), SIMD3(0.35, 0.4, 0.6), SIMD3(0.7, 0.65, 0.5), SIMD3(0.88, 0.88, 0.86)]
        for hdr in [false, true] {
            let kr: Float = hdr ? 0.2627 : 0.2126, kb: Float = hdr ? 0.0593 : 0.0722, kg = 1 - kr - kb
            guard let p = pixels(1920, 1080, hdr: hdr, level: 0) else { continue }
            CVBufferSetAttachment(p, kCVImageBufferYCbCrMatrixKey, hdr ? kCVImageBufferYCbCrMatrix_ITU_R_2020 : kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(p, kCVImageBufferColorPrimariesKey, hdr ? kCVImageBufferColorPrimaries_ITU_R_2020 : kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(p, kCVImageBufferTransferFunctionKey, hdr ? kCVImageBufferTransferFunction_ITU_R_2100_HLG : kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            // Ô xếp 3 cột 2 hàng, không đối xứng, để lộ ngay nếu hình bị lật
            func each(_ b: CVPixelBuffer, _ body: (_ plane: Int, _ x: Int, _ y: Int, _ tile: Int, UnsafeMutableRawPointer) -> Void, step: Int) {
                CVPixelBufferLockBaseAddress(b, [])
                for plane in 0..<2 {
                    let w = CVPixelBufferGetWidthOfPlane(b, plane), h = CVPixelBufferGetHeightOfPlane(b, plane), row = CVPixelBufferGetBytesPerRowOfPlane(b, plane)
                    guard let base = CVPixelBufferGetBaseAddressOfPlane(b, plane) else { continue }
                    for y in stride(from: 0, to: h, by: step) { for x in stride(from: 0, to: w, by: step) {
                        body(plane, x, y, x * 3 / w + (y * 2 / h) * 3, base + y * row)
                    } }
                }
                CVPixelBufferUnlockBaseAddress(b, [])
            }
            func code(_ v: SIMD3<Float>) -> SIMD3<Float> {
                let y = kr * v.x + kg * v.y + kb * v.z
                return SIMD3(16 + 219 * y, 128 + 224 * (v.z - y) / (2 * (1 - kb)), 128 + 224 * (v.x - y) / (2 * (1 - kr)))
            }
            let codes = tiles.map(code)
            each(p, { plane, x, _, t, row in
                func put(_ i: Int, _ v: Float) {
                    if hdr { row.assumingMemoryBound(to: UInt16.self)[i] = UInt16((v * 4).rounded()) << 6 } else { row.assumingMemoryBound(to: UInt8.self)[i] = UInt8(v.rounded()) }
                }
                if plane == 0 { put(x, codes[t].x) } else { put(x * 2, codes[t].y); put(x * 2 + 1, codes[t].z) }
            }, step: 1)
            var worst: Float = 0, name = "", ok = true
            let start = Date()
            for s in Style.allCases where s != .none {
                guard let q = renderer.apply(p, style: s, amount: 1) else { ok = false; break }
                var sum = [SIMD3<Float>](repeating: .zero, count: 6), n = [SIMD3<Float>](repeating: .zero, count: 6)
                each(q, { plane, x, _, t, row in
                    func get(_ i: Int) -> Float { hdr ? Float(row.assumingMemoryBound(to: UInt16.self)[i] >> 6) / 4 : Float(row.assumingMemoryBound(to: UInt8.self)[i]) }
                    if plane == 0 { sum[t].x += get(x); n[t].x += 1 } else { sum[t].y += get(x * 2); sum[t].z += get(x * 2 + 1); n[t].y += 1; n[t].z += 1 }
                }, step: 9)
                for t in 0..<6 {
                    let d = sum[t] / n[t] - code(s.apply(tiles[t], hlg: hdr, amount: 1)), e = max(abs(d.x), abs(d.y), abs(d.z))
                    if e > worst { worst = e; name = s.title }
                }
            }
            let ms = Date().timeIntervalSince(start) * 1000 / 9
            out.append(CheckLine(ok: ok && worst < 4, text: "Bộ lọc \(hdr ? "HDR 10 bit" : "8 bit"): GPU khớp công thức, lệch nhất \(String(format: "%.1f", worst))/255 \(name)"))
            out.append(CheckLine(ok: true, text: "Bộ lọc \(hdr ? "HDR" : "HD"): \(String(format: "%.1f", ms)) ms mỗi khung"))
        }
        return out
    }

    /// Ảnh giả có đèn và bóng đèn, đi qua đúng đường xử lý ảnh thật
    private static func ghosts() -> [CheckLine] {
        let gx = 1.2 * (Double(w) * (0.5 + 0.069) - 560) + Double(w) * 0.569, gy = 1.1 * (Double(h) / 2 - 24 - 660) + Double(h) / 2 - 24, r = 120.0
        func shot(_ ghost: Bool) -> Data? {
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let raw = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            for y in 0..<h { for x in 0..<w {
                let o = y * ctx.bytesPerRow + x * 4, lamp = hypot(Double(x) - 560, Double(y) - 660) < r
                let k = ghost ? 1 / (1 + exp((hypot(Double(x) - gx, Double(y) - gy) - r * 0.92) / 2)) : 0
                for (c, (base, add)) in zip([150.0, 132, 104], [0.018, 0.042, 0.016]).enumerated() {
                    raw[o + c] = lamp ? 255 : UInt8(min(255, pow(pow((base + Double((x / 40 + y / 40) % 2) * 6) / 255, 2.2) + add * k, 1 / 2.2) * 255))
                }
                raw[o + 3] = 255
            } }
            return ctx.makeImage().flatMap { PhotoFixer.encode($0, props: [kCGImagePropertyOrientation: 6]) }
        }
        func green(_ d: Data) -> Double {
            guard let image = PhotoFixer.open(d, flaws: Flaws(), zoom: 1)?.image,
                  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return 99 }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let raw = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return 99 }
            var s = 0.0
            for j in -30..<30 { for i in -30..<30 {
                let o = (Int(gy) + j) * ctx.bytesPerRow + (Int(gx) + i) * 4
                s += Double(raw[o + 1]) - (Double(raw[o]) + Double(raw[o + 2])) / 2
            } }
            return s / 3600
        }
        guard let dirty = shot(true), let clean = shot(false) else { return [CheckLine(ok: false, text: "Bóng đèn: không tạo được ảnh thử")] }
        let start = Date()
        let fixed = PhotoFixer.fix(dirty, flaws: Flaws(), zoom: 3, look: Look(ghost: true))
        let time = Date().timeIntervalSince(start), base = green(clean), was = green(dirty) - base, now = fixed.map { green($0) - base } ?? 99
        let all = PhotoFixer.fix(dirty, flaws: Flaws(), zoom: 3, look: Look(lift: 0.2, sharpen: 0.5, style: .noir, amount: 1, ghost: true))
        return [
            CheckLine(ok: was > 3.5 && abs(now) < 1.2, text: "Bóng đèn trong ảnh: độ xanh từ \(String(format: "%.1f", was)) còn \(String(format: "%.1f", now)), \(String(format: "%.1f", time)) giây"),
            CheckLine(ok: PhotoFixer.fix(clean, flaws: Flaws(), zoom: 3, look: Look(ghost: true)) == clean, text: "Bóng đèn: ảnh không có bóng thì giữ nguyên file gốc"),
            CheckLine(ok: all.map { abs(green($0)) < 1.5 } ?? false, text: "Ảnh có bộ lọc Đen trắng đậm: hết màu, vẫn lưu được")
        ]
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
