import Foundation

/// Ngưỡng tín hiệu để tính là cháy và sắp cháy
enum Clip {
    static let full: Float = 0.985
    static let near: Float = 0.92
    /// HDR (HLG): trắng thường nằm ở 0,75. Từ 0,88 trở lên thì màn hình và máy thường đã thấy trắng xoá.
    static let hdrFull: Float = 0.88
    static let hdrNear: Float = 0.82
    static let hdrMiddle: Float = 0.62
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

    static let high: Float = 0.0025   // bóng đèn nhỏ cỡ 0,4% khung hình cũng phải nhận ra
    static let low: Float = 0.0012

    mutating func reset() { self = ExposureGuard() }

    /// dt: giây
    mutating func step(_ l: Light, dt: Float) -> Float {
        // Độ sáng của cảnh nếu không hạ, để cảnh tối không bị kéo xuống quá tay
        let scene: Float = l.hdr ? l.middle - bias * 0.14 : l.middle * powf(2, -bias * 0.45)
        let dark: Float = l.hdr ? 0.28 : 0.08, dim: Float = l.hdr ? 0.40 : 0.18
        var floor: Float = scene < dark ? -0.8 : (scene < dim ? -1.3 : -2)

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
        let rest: Float = small ? -0.5 - 0.2 * min(1, startClip / 0.01) : -0.7
        if bias <= (small ? rest : -1.3), l.clipped > startClip * 0.75 { stuck = true }
        if stuck { floor = max(floor, rest) }

        // HDR: cả hình sáng gần mức trắng thì hạ thêm để còn chỗ cho vùng sáng
        let calm: Float = l.hdr ? max(-0.6, min(0, (Clip.hdrMiddle - scene) / 0.14)) : 0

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
