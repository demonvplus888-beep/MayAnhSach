import Foundation

/// 9 bộ lọc màu. Công thức riêng của app, gần với các bộ lọc trong Camera gốc.
enum Style: String, Codable, CaseIterable {
    case none, vivid, vividWarm, vividCool, dramatic, dramaticWarm, dramaticCool, mono, silver, noir

    var title: String {
        switch self {
        case .none: return "Gốc"
        case .vivid: return "Rực rỡ"
        case .vividWarm: return "Rực rỡ ấm"
        case .vividCool: return "Rực rỡ lạnh"
        case .dramatic: return "Kịch tính"
        case .dramaticWarm: return "Kịch tính ấm"
        case .dramaticCool: return "Kịch tính lạnh"
        case .mono: return "Đơn sắc"
        case .silver: return "Tông bạc"
        case .noir: return "Đen trắng đậm"
        }
    }

    private struct Recipe { var contrast: Float = 0, color: Float = 0, warm: Float = 0, lift: Float = 0, gray = false }
    private var recipe: Recipe {
        switch self {
        case .none: return Recipe()
        case .vivid: return Recipe(contrast: 0.16, color: 0.42)
        case .vividWarm: return Recipe(contrast: 0.16, color: 0.36, warm: 0.07)
        case .vividCool: return Recipe(contrast: 0.16, color: 0.36, warm: -0.07)
        case .dramatic: return Recipe(contrast: 0.32, color: -0.22, lift: -0.05)
        case .dramaticWarm: return Recipe(contrast: 0.32, color: -0.18, warm: 0.08, lift: -0.05)
        case .dramaticCool: return Recipe(contrast: 0.32, color: -0.18, warm: -0.08, lift: -0.05)
        case .mono: return Recipe(contrast: 0.06, gray: true)
        case .silver: return Recipe(contrast: 0.12, lift: 0.09, gray: true)
        case .noir: return Recipe(contrast: 0.46, lift: -0.06, gray: true)
        }
    }

    /// Màu vào và ra là tín hiệu 0...1. Với HDR (HLG), 0,75 là mức trắng thường; phần sáng hơn được giữ nguyên độ sáng.
    func apply(_ c: SIMD3<Float>, hlg: Bool, amount: Float) -> SIMD3<Float> {
        if self == .none { return c }
        let p = recipe, white: Float = hlg ? 0.75 : 1
        var v = c / white
        let weights = hlg ? SIMD3<Float>(0.2627, 0.678, 0.0593) : SIMD3<Float>(0.2126, 0.7152, 0.0722)
        func curve(_ x: Float) -> Float {
            if x >= 1 || x <= 0 { return x }
            return x + 2 * p.contrast * x * (1 - x) * (2 * x - 1) + p.lift * 4 * x * (1 - x) * (1 - x)
        }
        if p.gray {
            let y = curve((v * weights).sum())
            v = SIMD3<Float>(repeating: y)
        } else {
            for i in 0..<3 { v[i] = curve(v[i]) }
            v *= SIMD3<Float>(1 + p.warm, 1 + p.warm * 0.15, 1 - p.warm)
            let y = (v * weights).sum(), spread = min(1, max(0, v.max() - v.min()))
            // Màu nhạt được đẩy nhiều, màu đã đậm đẩy ít để da và biển hiệu không bị gắt
            v = SIMD3<Float>(repeating: y) + (v - y) * (1 + p.color * (p.color > 0 ? 1 - spread * 0.6 : 1))
        }
        let out = c + (v * white - c) * min(1, max(0, amount))
        return out.clamped(lowerBound: SIMD3<Float>(repeating: 0), upperBound: SIMD3<Float>(repeating: 1))
    }

    static let size = 33

    /// Bảng màu 3 chiều, đỏ chạy nhanh nhất
    func cube(hlg: Bool, amount: Float) -> [Float] {
        let n = Self.size
        var out = [Float]()
        out.reserveCapacity(n * n * n * 4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let v = apply(SIMD3(Float(r), Float(g), Float(b)) / Float(n - 1), hlg: hlg, amount: amount)
            out += [v.x, v.y, v.z, 1]
        } } }
        return out
    }
}
