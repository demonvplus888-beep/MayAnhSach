import AVFoundation
import CoreVideo
import SwiftUI

struct CheckLine: Identifiable {
    let id = UUID()
    let ok: Bool
    let text: String
}

/// Kiểm tra từng phần trên chính chiếc máy này: ống kính, định dạng, AI, tốc độ vá.
enum Diagnostics {
    static func run() -> [CheckLine] {
        var out: [CheckLine] = []
        func add(_ ok: Bool, _ text: String) { out.append(CheckLine(ok: ok, text: text)) }

        let kinds: [(AVCaptureDevice.DeviceType, AVCaptureDevice.Position, String)] = [
            (.builtInUltraWideCamera, .back, "0,5×"), (.builtInWideAngleCamera, .back, "1×"),
            (.builtInTelephotoCamera, .back, "Tele"), (.builtInWideAngleCamera, .front, "Trước")]
        for (type, side, name) in kinds {
            guard let d = AVCaptureDevice.default(type, for: .video, position: side) else {
                add(false, "\(name): không thấy ống kính")
                continue
            }
            let big = d.formats.flatMap { $0.supportedMaxPhotoDimensions }.map { Int($0.width) * Int($0.height) }.max() ?? 0
            add(true, "\(name): ảnh tối đa \(Int((Double(big) / 1_000_000).rounded())) MP")
            add(FormatPicker.pick(d, width: 3840, fps: 60, hdr: true) != nil, "\(name): 4K 60 fps HDR")
            add(FormatPicker.pick(d, width: 1920, fps: 120, hdr: false) != nil, "\(name): quay chậm 120 fps")
            if side == .back { add(FormatPicker.pick(d, width: 1920, fps: 240, hdr: false) != nil, "\(name): quay chậm 240 fps") }
        }

        let types: [(OSType, Int, Int, String)] = [
            (kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 1920, 1080, "1080p"),
            (kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, 3840, 2160, "4K HDR")]
        for (type, w, h, name) in types {
            var p: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, w, h, type, nil, &p)
            guard let p else { add(false, "\(name): không tạo được khung hình thử"); continue }
            let test = Flaws(spots: [Spot(x: -0.073, y: -0.219, r: 0.0075)], halo: Halo(x: -0.079, y: -0.2115))
            let memory = HealMemory(), haloMemory = HaloMemory()
            let start = Date()
            for _ in 0..<20 { PixelAccess.heal(p, flaws: test, zoom: 1, memory: memory, haloMemory: haloMemory) }
            let ms = Date().timeIntervalSince(start) * 50
            add(ms < (w > 2000 ? 12 : 3.5), "Vá \(name): " + String(format: "%.1f ms mỗi khung", ms))
        }

        let result = Inpainter.shared.selfTest()
        add(result != nil, result.map { String(format: "AI LaMa chạy được: %.1f giây", $0) } ?? "AI LaMa không chạy, app sẽ dùng cách vá nhanh")
        return out
    }
}

struct DiagnosticsView: View {
    @State private var lines: [CheckLine] = []
    @State private var running = true

    var body: some View {
        NavigationStack {
            List {
                if running { ProgressView("Đang kiểm tra…") }
                ForEach(lines) { line in
                    Label(line.text, systemImage: line.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(line.ok ? Color.green : Color.red)
                }
                if !running {
                    Text("Chụp màn hình trang này gửi lại nếu có mục màu đỏ.").font(.footnote)
                }
            }
            .navigationTitle("Kiểm tra máy")
        }
        .task {
            let found = await Task.detached { Diagnostics.run() }.value
            lines = found + (await PipelineTest.run())
            running = false
        }
    }
}
