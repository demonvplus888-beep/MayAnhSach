import Foundation

/// Quầng tối mờ cố định trên cảm biến. Ánh sáng chỉ bị giảm chứ không mất, nên bù lại được và giữ nguyên chi tiết.
struct Halo: Codable, Equatable {
    var x: Double
    var y: Double
    var strength: Double = 1
    var span: Double = 0.024
}

/// Trạng thái giữa các khung hình: phần sai lệch còn lại của cảm biến, học dần theo thời gian.
final class HaloMemory {
    var residual = [Float](repeating: 0, count: HaloFixer.g * HaloFixer.g * 3)
    var weight = [Float](repeating: 0, count: HaloFixer.g * HaloFixer.g)
    var warm = false
    func reset() { warm = false }
}

/// Các vết cố định của một ống kính
struct Flaws: Codable {
    var spots: [Spot] = []
    var halo: Halo?
    var isEmpty: Bool { spots.isEmpty && halo == nil }
}

/// Đọc điểm ảnh theo (độ sáng, Cb, Cr) thang 0...1; ghi bằng hệ số sáng và phần cộng thêm vào màu.
protocol Region {
    var width: Int { get }
    var height: Int { get }
    func read(_ x: Int, _ y: Int) -> SIMD3<Float>
    func write(_ x: Int, _ y: Int, _ k: SIMD3<Float>)
}

struct YUVRegion<T: FixedWidthInteger & UnsignedInteger>: Region {
    let l: Bitmap<T>
    let c: Bitmap<T>
    let black: Float
    let top = Float(T.max) + 1
    var width: Int { l.width }
    var height: Int { l.height }

    init?(_ layers: [Layer<T>], black: Float) {
        guard layers.count == 2 else { return nil }
        l = layers[0].map
        c = layers[1].map
        self.black = black * (Float(T.max) + 1)
    }

    @inline(__always)
    func read(_ x: Int, _ y: Int) -> SIMD3<Float> {
        SIMD3((l.at(x, y, 0) - black) / top, c.at(x / 2, y / 2, 0) / top - 0.5, c.at(x / 2, y / 2, 1) / top - 0.5)
    }

    @inline(__always)
    func write(_ x: Int, _ y: Int, _ k: SIMD3<Float>) {
        if x & 1 == 0, y & 1 == 0, x / 2 < c.width, y / 2 < c.height {
            c.set(x / 2, y / 2, 0, c.at(x / 2, y / 2, 0) + k.y * top)
            c.set(x / 2, y / 2, 1, c.at(x / 2, y / 2, 1) + k.z * top)
        }
        l.set(x, y, 0, (l.at(x, y, 0) - black) * k.x + black)
    }
}

struct RGBRegion: Region {
    let m: Bitmap<UInt8>
    var width: Int { m.width }
    var height: Int { m.height }

    @inline(__always)
    func read(_ x: Int, _ y: Int) -> SIMD3<Float> {
        let r = m.at(x, y, 0), g = m.at(x, y, 1), b = m.at(x, y, 2)
        let l = 0.299 * r + 0.587 * g + 0.114 * b
        return SIMD3(l, 0.564 * (b - l), 0.713 * (r - l)) / 256
    }

    @inline(__always)
    func write(_ x: Int, _ y: Int, _ k: SIMD3<Float>) {
        // Nhân cả ba kênh để giữ độ đậm màu, rồi chỉnh phần ám màu
        let cb = k.y * 256, cr = k.z * 256
        m.set(x, y, 0, m.at(x, y, 0) * k.x + 1.402 * cr)
        m.set(x, y, 1, m.at(x, y, 1) * k.x - 0.344 * cb - 0.714 * cr)
        m.set(x, y, 2, m.at(x, y, 2) * k.x + 1.772 * cb)
    }
}

/// Bản đồ sáng HDR, chỉ có một kênh
struct GrayRegion: Region {
    let m: Bitmap<UInt8>
    var width: Int { m.width }
    var height: Int { m.height }
    func read(_ x: Int, _ y: Int) -> SIMD3<Float> { SIMD3(m.at(x, y, 0) / 256, 0, 0) }
    func write(_ x: Int, _ y: Int, _ k: SIMD3<Float>) { m.set(x, y, 0, m.at(x, y, 0) * k.x) }
}

enum HaloFixer {
    static let g = 36              // lưới g×g phủ từ -reach đến +reach lần bán kính quầng
    static let reach = 1.6
    /// Mức tối theo khoảng cách tới tâm (phần của span), đo từ ảnh thật của máy
    private static let table: [Float] = [0.095, 0.088, 0.078, 0.066, 0.054, 0.045, 0.036, 0.026, 0.015, 0.005, 0]

    static func dark(_ t: Float) -> Float {
        if t >= 1 { return 0 }
        let p = t * 10, i = Int(p)
        return table[i] + (table[i + 1] - table[i]) * (p - Float(i))
    }

    /// Mặt phẳng a·x + b·y + c khớp với nền, bỏ qua vật thể khác nền.
    private static func plane(_ v: [SIMD3<Float>], _ px: [Float], _ idx: [Int]) -> (p: [SIMD3<Float>], inliers: Float)? {
        guard idx.count > 20 else { return nil }
        let sorted = idx.map { v[$0].x }.sorted()
        // Chọn mức sáng có nhiều ô nhất, để cạnh tường hay mép cửa không kéo lệch
        var level = sorted[sorted.count / 2], most = 0
        for q in Swift.stride(from: 0, to: sorted.count, by: max(1, sorted.count / 24)) {
            let n = sorted.reduce(0) { $0 + (abs($1 - sorted[q]) < 0.05 * sorted[q] + 0.004 ? 1 : 0) }
            if n > most { most = n; level = sorted[q] }
        }
        guard level > 0.03 else { return nil }
        var p = [SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 0), SIMD3<Float>(level, 0, 0)]
        var used = 0
        for round in 0..<3 {
            let limit = (round == 0 ? 0.07 : 0.03) * level + 0.004
            var m = [Double](repeating: 0, count: 6), r = [SIMD3<Double>](repeating: .zero, count: 3)
            used = 0
            for i in idx {
                let x = px[i % g], y = px[i / g]
                if abs(v[i].x - (p[0].x * x + p[1].x * y + p[2].x)) > limit { continue }
                let dx = Double(x), dy = Double(y), d = SIMD3<Double>(v[i])
                m[0] += dx * dx; m[1] += dx * dy; m[2] += dx; m[3] += dy * dy; m[4] += dy; m[5] += 1
                r[0] += d * dx; r[1] += d * dy; r[2] += d
                used += 1
            }
            guard used > 16 else { return nil }
            let c00: Double = m[3] * m[5] - m[4] * m[4], c01: Double = m[2] * m[4] - m[1] * m[5], c02: Double = m[1] * m[4] - m[2] * m[3]
            let c11: Double = m[0] * m[5] - m[2] * m[2], c12: Double = m[1] * m[2] - m[0] * m[4], c22: Double = m[0] * m[3] - m[1] * m[1]
            let det: Double = m[0] * c00 + m[1] * c01 + m[2] * c02
            guard abs(det) > 1e-6 else { return nil }
            func mix(_ u: Double, _ v: Double, _ w: Double) -> SIMD3<Double> {
                let one: SIMD3<Double> = r[0] * u, two: SIMD3<Double> = r[1] * v, three: SIMD3<Double> = r[2] * w
                return one + two + three
            }
            let a = mix(c00, c01, c02), b = mix(c01, c11, c12), c = mix(c02, c12, c22)
            p = [SIMD3<Float>(a / det), SIMD3<Float>(b / det), SIMD3<Float>(c / det)]
        }
        return (p, Float(used) / Float(idx.count))
    }

    /// Xoá quầng. Trả về vị trí và độ mạnh đã đo lại nếu nền đủ phẳng để đo.
    @discardableResult
    static func fix<R: Region>(_ a: R, halo: Halo, zoom: Double, memory: HaloMemory? = nil, track: Bool = true) -> Halo? {
        let long = Double(max(a.width, a.height)) * zoom
        var cx = Double(a.width) / 2 + halo.x * long, cy = Double(a.height) / 2 + halo.y * long
        let s = halo.span * long
        guard s > 4, cx > -s, cy > -s, cx < Double(a.width) + s, cy < Double(a.height) + s else { return nil }
        let cell = 2 * reach * s / Double(g)
        let pos = (0..<g).map { Float((Double($0) + 0.5) * 2 * reach / Double(g) - reach) }

        func sample() -> [SIMD3<Float>] {
            var v = [SIMD3<Float>](repeating: .zero, count: g * g)
            let n = max(1, min(5, Int(cell)))
            for j in 0..<g {
                for i in 0..<g {
                    var sum = SIMD3<Float>.zero
                    for q in 0..<n {
                        for p in 0..<n {
                            let x = cx - reach * s + (Double(i) + (Double(p) + 0.5) / Double(n)) * cell
                            let y = cy - reach * s + (Double(j) + (Double(q) + 0.5) / Double(n)) * cell
                            sum += a.read(min(a.width - 1, max(0, Int(x))), min(a.height - 1, max(0, Int(y))))
                        }
                    }
                    v[j * g + i] = sum / Float(n * n)
                }
            }
            return v
        }
        let outer = (0..<g * g).filter { let r = hypot(pos[$0 % g], pos[$0 / g]); return r > 1.12 && r < 1.58 }
        var v = sample()
        var fit = plane(v, pos, outer)
        func level(_ x: Float, _ y: Float) -> SIMD3<Float> {
            guard let p = fit?.p else { return SIMD3<Float>(1, 0, 0) }
            let sx: SIMD3<Float> = p[0] * x, sy: SIMD3<Float> = p[1] * y
            return sx + sy + p[2]
        }

        // Nền phẳng thì đo lại tâm và độ mạnh của quầng
        var strength = Float(halo.strength)
        var measured: Halo?
        if track, let f = fit, f.inliers > 0.8 {
            var top: (score: Float, i: Int, j: Int, k: Float) = (0, 0, 0, 1)
            var lost = [Float](repeating: 0, count: g * g)
            for k in lost.indices { lost[k] = 1 - v[k].x / max(0.01, level(pos[k % g], pos[k / g]).x) }
            for dj in -4...4 {
                for di in -4...4 {
                    let ox = Float(di) * pos[1] - Float(di) * pos[0], oy = Float(dj) * pos[1] - Float(dj) * pos[0]
                    var dm: Float = 0, mm: Float = 0, dd: Float = 0
                    for j in 0..<g {
                        for i in 0..<g {
                            let d = lost[j * g + i], ax = pos[i] - ox, ay = pos[j] - oy
                            let r = (ax * ax + ay * ay).squareRoot()
                            if r > 1.1 || abs(d) > 0.25 { continue }
                            let m = dark(r)
                            dm += d * m; mm += m * m; dd += d * d
                        }
                    }
                    let score = dm / max(1e-9, (mm * dd).squareRoot())
                    if score > top.score { top = (score, di, dj, dm / mm) }
                }
            }
            if top.score > 0.86, top.k > 0.35, top.k < 2 {
                strength = top.k
                if top.i != 0 || top.j != 0 {
                    cx += Double(top.i) * cell
                    cy += Double(top.j) * cell
                    memory?.reset()
                    v = sample()
                    fit = plane(v, pos, outer)
                }
                measured = Halo(x: (cx - Double(a.width) / 2) / long, y: (cy - Double(a.height) / 2) / long,
                                strength: Double(strength), span: halo.span)
            }
        }

        // Phần sai lệch còn lại so với nền, chỉ ở những ô đúng là nền
        var rest = [Float](repeating: 0, count: g * g * 3)
        var sure = [Float](repeating: 0, count: g * g)
        if let f = fit, f.inliers > 0.3 {
            let trust = min(1, (f.inliers - 0.3) / 0.2)
            for j in 0..<g {
                for i in 0..<g {
                    let r = hypot(pos[i], pos[j]), base = level(pos[i], pos[j]), at = v[j * g + i]
                    let m = 1 - strength * dark(r)
                    let e = at.x / m / base.x - 1
                    let tint: Float = max(abs(at.y - base.y), abs(at.z - base.z)) / base.x
                    let near: Float = max(0, min(1, (0.07 - abs(e)) / 0.03))
                    let same: Float = max(0, min(1, (0.07 - tint) / 0.03))
                    let edge: Float = max(0, min(1, (1.45 - r) / 0.3))
                    let w: Float = trust * near * same * edge
                    let k = j * g + i
                    sure[k] = w
                    rest[k * 3] = e
                    rest[k * 3 + 1] = at.y / m - base.y
                    rest[k * 3 + 2] = at.z / m - base.z
                }
            }
        }
        if let memory {
            for k in 0..<g * g {
                let mix: Float = memory.warm ? 0.12 : 1
                memory.weight[k] += (sure[k] - memory.weight[k]) * max(mix, sure[k] < memory.weight[k] ? 0.5 : mix)
                for c in 0..<3 where sure[k] > 0.2 { memory.residual[k * 3 + c] += (rest[k * 3 + c] - memory.residual[k * 3 + c]) * mix }
                sure[k] = min(sure[k], memory.weight[k])
                for c in 0..<3 { rest[k * 3 + c] = memory.residual[k * 3 + c] }
            }
            memory.warm = true
        }
        // Làm mượt lưới để không thấy ô vuông
        var smooth = [SIMD4<Float>](repeating: .zero, count: g * g)
        for j in 0..<g {
            for i in 0..<g {
                var sum = SIMD4<Float>.zero, total: Float = 0
                for q in max(0, j - 1)...min(g - 1, j + 1) {
                    for p in max(0, i - 1)...min(g - 1, i + 1) {
                        let k = q * g + p, w: Float = (p == i ? 2 : 1) * (q == j ? 2 : 1)
                        let one4 = SIMD4<Float>(rest[k * 3], rest[k * 3 + 1], rest[k * 3 + 2], 1)
                        sum += one4 * (w * sure[k])
                        total += w
                    }
                }
                let clean = sum.w > 0 ? SIMD4(sum.x / sum.w, sum.y / sum.w, sum.z / sum.w, 0) : .zero
                let w = sum.w / total
                smooth[j * g + i] = SIMD4(clean.x * w, clean.y * w, clean.z * w, w)
            }
        }

        let size = Int(reach * s), mx = Int(cx.rounded()), my = Int(cy.rounded())
        let left = Float(cx - reach * s), up = Float(cy - reach * s), inv = 1 / Float(cell), one = 1 / Float(s)
        let fx = Float(cx), fy = Float(cy), last = Float(g - 1) - 0.001
        guard mx + size >= 0, my + size >= 0, mx - size < a.width, my - size < a.height else { return measured }
        smooth.withUnsafeBufferPointer { sm in
            // Bảng tra theo bình phương khoảng cách, đủ mịn để không thấy bậc
            let lut = (0...512).map { 1 - strength * dark((Float($0) / 512).squareRoot()) }
            lut.withUnsafeBufferPointer { lut in
            for y in max(0, my - size)...min(a.height - 1, my + size) {
                let dy = (Float(y) - fy) * one
                let t = min(last, max(0, (Float(y) + 0.5 - up) * inv - 0.5)), j = Int(t), pt = t - Float(j)
                for x in max(0, mx - size)...min(a.width - 1, mx + size) {
                    let dx = (Float(x) - fx) * one, rr = dx * dx + dy * dy
                    if rr > 2.25 { continue }
                    let u = min(last, max(0, (Float(x) + 0.5 - left) * inv - 0.5)), i = Int(u), pu = u - Float(i), k = j * g + i
                    let above: SIMD4<Float> = sm[k] + (sm[k + 1] - sm[k]) * pu
                    let below: SIMD4<Float> = sm[k + g] + (sm[k + g + 1] - sm[k + g]) * pu
                    let e: SIMD4<Float> = above + (below - above) * pt
                    let q = min(511.99, rr * 512), n = Int(q)
                    let m: Float = rr >= 1 ? 1 : lut[n] + (lut[n + 1] - lut[n]) * (q - Float(n))
                    let gain: Float = 1 / (m * (1 + e.x))
                    a.write(x, y, SIMD3<Float>(gain, -e.y, -e.z))
                }
            }
            }
        }
        return measured
    }
}
