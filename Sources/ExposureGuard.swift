import Foundation

/// Ngưỡng tín hiệu để tính là cháy và sắp cháy
enum Clip {
    static let full: Float = 0.985
    static let near: Float = 0.92
}

/// Tự hạ sáng khi có đèn hoặc cửa sổ sắp cháy trắng, rồi trả lại từ từ. Đơn vị là EV, luôn nhỏ hơn hoặc bằng 0.
struct ExposureGuard {
    private(set) var bias: Float = 0
    private var startClip: Float = 0
    private var stuck = false

    static let high: Float = 0.010   // phần hình cháy trắng cho phép
    static let low: Float = 0.003

    mutating func reset() { self = ExposureGuard() }

    /// clipped: phần điểm ảnh cháy trắng; near: phần sắp cháy, còn thì chưa nâng sáng lại (để không chập chờn); middle: độ sáng trung vị (0...1); dt: giây
    mutating func step(clipped: Float, near: Float, middle: Float, dt: Float) -> Float {
        // Độ sáng của cảnh nếu không hạ, để cảnh tối không bị kéo xuống quá tay
        let scene = middle * powf(2, -bias * 0.45)
        var floor: Float = scene < 0.08 ? -0.8 : (scene < 0.18 ? -1.3 : -2)

        if bias > -0.05 {
            startClip = clipped
            stuck = false
        } else if clipped > startClip * 2 + 0.01 {
            startClip = clipped   // cảnh đã đổi
            stuck = false
        }
        // Bóng đèn quá chói: hạ thêm cũng không bớt cháy, chỉ làm tối cả hình
        // Vùng cháy nhỏ thường là đèn, vùng lớn thường là cửa sổ hay bầu trời nên thử hạ sâu hơn
        let probe: Float = startClip < 0.03 ? -0.7 : -1.3
        if bias <= probe, clipped > startClip * 0.75 { stuck = true }
        if stuck { floor = max(floor, -0.7) }

        if clipped > Self.high, bias > floor {
            let speed = min(1.5, 0.3 + (clipped - Self.high) * 20)
            bias = max(floor, bias - speed * dt)
        } else if bias < floor {
            bias = min(floor, bias + 0.6 * dt)
        } else if near < Self.low, bias < 0 {
            bias = min(0, bias + 0.4 * dt)
        }
        return bias
    }
}
