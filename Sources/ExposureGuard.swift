import Foundation

/// Ngưỡng tín hiệu để tính là cháy và sắp cháy
enum Clip {
    static let full: Float = 0.985
    static let near: Float = 0.92
    /// HDR (HLG): trắng thường nằm ở 0,75 nhưng còn chỗ tới 1. Chỉ từ 0,96 mới là cháy thật.
    static let hdrFull: Float = 0.96
    static let hdrNear: Float = 0.90
    static let hdrMiddle: Float = 0.72
}

/// Độ sáng của một khung hình
struct Light {
    var clipped: Float   // phần điểm ảnh cháy trắng
    var near: Float      // phần sắp cháy, còn thì chưa nâng sáng lại (để không chập chờn)
    var middle: Float    // độ sáng trung vị (0...1)
    var hdr = false
}

/// Tự hạ sáng khi có đèn hoặc cửa sổ sắp cháy trắng, rồi trả lại từ từ. Đơn vị là EV, luôn nhỏ hơn hoặc bằng 0.
struct ExposureGuard {
    private(set) var bias: Float = 0
    private var startClip: Float = 0
    private var stuck = false
    private var seen = -1.0      // khung hình đã đo gần nhất
    private var changed = -1.0   // lần đổi sáng gần nhất

    static let high: Float = 0.0025   // bóng đèn nhỏ cỡ 0,4% khung hình cũng phải nhận ra
    static let low: Float = 0.0012

    mutating func reset() { self = ExposureGuard() }

    /// Nên đo khung hình chụp lúc `taken` không? Khung hình có thể tới trễ: phải đợi thấy kết quả của lần chỉnh trước
    /// rồi mới chỉnh tiếp, nếu không sẽ hạ sáng quá tay.
    func wants(_ taken: Double) -> Bool { abs(taken - seen) >= 0.12 && taken > changed + 0.05 }

    /// `clock` là giờ hiện tại, cùng đồng hồ với `taken`
    mutating func look(_ l: Light, taken: Double, clock: Double) -> Float {
        let old = bias, dt = seen < 0 ? 0.12 : min(0.25, max(0.03, abs(taken - seen)))
        seen = taken
        let now = step(l, dt: Float(dt))
        if abs(now - old) > 0.001 { changed = clock }
        return now
    }

    /// dt: giây
    mutating func step(_ l: Light, dt: Float) -> Float {
        // Độ sáng của cảnh nếu không hạ, để cảnh tối không bị kéo xuống quá tay
        let scene: Float = l.hdr ? l.middle - bias * 0.14 : l.middle * powf(2, -bias * 0.45)
        let dark: Float = l.hdr ? 0.30 : 0.15, dim: Float = l.hdr ? 0.50 : 0.42
        var floor: Float = scene < dark ? -0.35 : (scene < dim ? -0.6 : (l.hdr ? -0.6 : -1.5))

        if bias > -0.05 {
            startClip = l.clipped
            stuck = false
        } else if l.clipped > startClip * 2 + 0.01 {
            startClip = l.clipped   // cảnh đã đổi
            stuck = false
        }
        // Bóng đèn quá chói: hạ thêm cũng không bớt cháy, chỉ làm tối cả hình.
        // Vùng cháy nhỏ thường là đèn, vùng lớn thường là cửa sổ hay bầu trời nên thử hạ sâu hơn
        let small = startClip < 0.03
        let rest: Float = small ? -0.45 - 0.2 * min(1, startClip / 0.01) : -0.7
        if bias <= (l.hdr ? -0.35 : (small ? rest : -1.3)), l.clipped > startClip * 0.75 { stuck = true }
        if stuck { floor = max(floor, l.hdr ? -0.35 : rest) }

        // HDR: cả hình sáng gần mức trắng thì hạ thêm để còn chỗ cho vùng sáng
        let calm: Float = l.hdr ? max(-0.25, min(0, (Clip.hdrMiddle - scene) / 0.14)) : 0

        if l.clipped > Self.high, bias > floor {
            let speed = min(1.5, 0.35 + (l.clipped - Self.high) * 20)
            bias = max(floor, bias - speed * dt)
        } else if bias < floor {
            bias = min(floor, bias + 0.6 * dt)
        } else if bias > calm + 0.04 {
            bias = max(calm, bias - 0.5 * dt)
        } else if l.near < Self.low, bias < (calm < 0 ? calm - 0.04 : 0) {
            bias = min(calm, bias + 0.4 * dt)
        }
        return bias
    }
}
