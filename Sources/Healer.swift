import Foundation

/// Vị trí chấm trên cảm biến (khung ngang gốc): lệch so với tâm, chia cho cạnh dài.
struct Spot: Codable, Identifiable, Equatable {
    var id = UUID()
    var x: Double
    var y: Double
    var r: Double = 0.011
}

/// Một mặt phẳng điểm ảnh. RGBA có stride 4, độ sáng Y có stride 1, màu CbCr có stride 2.
struct Bitmap<T: FixedWidthInteger & UnsignedInteger> {
    let base: UnsafeMutablePointer<T>
    let width: Int
    let height: Int
    let row: Int        // số phần tử mỗi hàng, không phải số byte
    let stride: Int
    let channels: Int
    var step: Float = 1 // 64 với dữ liệu 10 bit nằm ở 10 bit cao

    @inline(__always)
    func at(_ x: Int, _ y: Int, _ c: Int) -> Float {
        let cx = min(width - 1, max(0, x))
        let cy = min(height - 1, max(0, y))
        return Float(base[cy * row + cx * stride + c])
    }

    @inline(__always)
    func set(_ x: Int, _ y: Int, _ c: Int, _ v: Float) {
        let top = Float(T.max) + 1 - step
        base[y * row + x * stride + c] = T(min(top, max(0, (v / step).rounded() * step)))
    }
}

/// Các mặt phẳng của cùng một khung hình. `scale` là số lần nhỏ hơn mặt phẳng đầu.
struct Layer<T: FixedWidthInteger & UnsignedInteger> {
    let map: Bitmap<T>
    let scale: Int
}

struct Circle2: Equatable {
    var x: Int
    var y: Int
    var r: Int
}

/// Nhớ vùng lấy vân của khung hình trước để video không bị nhấp nháy.
final class HealMemory {
    var choice: [Int: Int] = [:]
}

enum Healer {
    static let n = 72
    static let cosT: [Float] = (0..<72).map { Float(cos(Double($0) * 2 * Double.pi / 72)) }
    static let sinT: [Float] = (0..<72).map { Float(sin(Double($0) * 2 * Double.pi / 72)) }

    static func circle(_ s: Spot, width: Int, height: Int, zoom: Double) -> Circle2 {
        let long = Double(max(width, height))
        return Circle2(x: Int((Double(width) / 2 + s.x * zoom * long).rounded()),
                       y: Int((Double(height) / 2 + s.y * zoom * long).rounded()),
                       r: max(3, Int((s.r * zoom * long).rounded(.up))))
    }

    /// Vá nhanh, dùng cho từng khung hình video.
    static func healAll<T>(_ spots: [Spot], in layers: [Layer<T>], zoom: Double, memory: HealMemory? = nil) {
        guard let main = layers.first?.map else { return }
        let all = spots.map { circle($0, width: main.width, height: main.height, zoom: zoom) }
        for i in all.indices {
            let c = all[i]
            if c.x < 0 || c.y < 0 || c.x >= main.width || c.y >= main.height { continue }
            var others = all
            others.remove(at: i)
            heal(c, index: i, others: others, in: layers, memory: memory)
        }
    }

    private static func shrink(_ c: Circle2, _ scale: Int) -> Circle2 {
        scale == 1 ? c : Circle2(x: c.x / scale, y: c.y / scale, r: max(2, (c.r + scale - 1) / scale))
    }

    static func ring<T>(_ map: Bitmap<T>, _ ax: Int, _ ay: Int, _ r: Int) -> [Float] {
        let k = map.channels
        var out = [Float](repeating: 0, count: n * k)
        for i in 0..<n {
            let x = ax + Int((Float(r) * cosT[i]).rounded())
            let y = ay + Int((Float(r) * sinT[i]).rounded())
            for c in 0..<k {
                var s: Float = map.at(x, y, c) * 2
                s += map.at(x - 1, y, c)
                s += map.at(x + 1, y, c)
                s += map.at(x, y - 1, c)
                s += map.at(x, y + 1, c)
                out[i * k + c] = s / 6
            }
        }
        return out
    }

    /// Lấy vân từ vùng bên cạnh, bù màu theo viền (tích phân Poisson trên hình tròn).
    private static func heal<T>(_ c: Circle2, index: Int, others: [Circle2], in layers: [Layer<T>], memory: HealMemory?) {
        let main = layers[0].map
        let circles = layers.map { shrink(c, $0.scale) }
        let edges = layers.indices.map { ring(layers[$0].map, circles[$0].x, circles[$0].y, circles[$0].r) }
        var best = Float.greatestFiniteMagnitude
        var diffs = edges
        var dx = 0, dy = 0, pick = -1, id = -1

        for k in [2.2, 2.5] {
            for a in 0..<24 {
                id += 1
                let t = Double(a) * Double.pi / 12
                // Bội số 2 để vùng màu CbCr khớp với vùng sáng
                let ox = Int((k * Double(c.r) * cos(t) / 2).rounded()) * 2
                let oy = Int((k * Double(c.r) * sin(t) / 2).rounded()) * 2
                let sx = c.x + ox, sy = c.y + oy
                if sx - c.r < 0 || sy - c.r < 0 || sx + c.r >= main.width || sy + c.r >= main.height { continue }
                let hit = others.contains { hypot(Double($0.x - sx), Double($0.y - sy)) < Double(c.r + $0.r) }
                if hit { continue }

                var cost: Float = 0
                var trial: [[Float]] = []
                for l in layers.indices {
                    let ch = layers[l].map.channels, s = layers[l].scale
                    var q = ring(layers[l].map, circles[l].x + ox / s, circles[l].y + oy / s, circles[l].r)
                    var mean = [Float](repeating: 0, count: ch)
                    for i in q.indices {
                        q[i] = edges[l][i] - q[i]
                        mean[i % ch] += q[i] / Float(n)
                    }
                    for i in q.indices {
                        let m = mean[i % ch]
                        cost += abs(q[i] - m) + 0.25 * abs(m)
                    }
                    trial.append(q)
                }
                if memory?.choice[index] == id { cost *= 0.6 }
                if cost < best {
                    best = cost
                    diffs = trial
                    dx = ox
                    dy = oy
                    pick = id
                }
            }
        }
        memory?.choice[index] = pick

        for l in layers.indices {
            let map = layers[l].map, s = layers[l].scale
            let ox = dx / s, oy = dy / s, use = pick >= 0
            fill(circles[l], diff: diffs[l], in: map) { x, y, k in use ? map.at(x + ox, y + oy, k) : 0 }
        }
    }

    /// Dán nội dung mới vào hình tròn, bù màu để viền liền với ảnh.
    static func paste<T>(_ c: Circle2, in map: Bitmap<T>, source: (Int, Int, Int) -> Float) {
        let k = map.channels
        var diff = ring(map, c.x, c.y, c.r)
        for i in 0..<n {
            let x = c.x + Int((Float(c.r) * cosT[i]).rounded())
            let y = c.y + Int((Float(c.r) * sinT[i]).rounded())
            for ch in 0..<k { diff[i * k + ch] -= source(x, y, ch) }
        }
        fill(c, diff: diff, in: map, source: source)
    }

    private static func fill<T>(_ c: Circle2, diff: [Float], in map: Bitmap<T>, source: (Int, Int, Int) -> Float) {
        let r = c.r, k = map.channels
        let rr = Float(r * r)
        diff.withUnsafeBufferPointer { d in
            cosT.withUnsafeBufferPointer { co in
                sinT.withUnsafeBufferPointer { si in
                    for y in -r...r {
                        let py = c.y + y
                        if py < 0 || py >= map.height { continue }
                        for x in -r...r {
                            let px = c.x + x
                            let q = Float(x * x + y * y)
                            if px < 0 || px >= map.width || q >= rr { continue }
                            var total: Float = 0
                            var v = SIMD4<Float>(repeating: 0)
                            let fx = 2 * Float(r) * Float(x), fy = 2 * Float(r) * Float(y), whole = rr + q + 0.5
                            for i in 0..<n {
                                let w = 1 / (whole - fx * co[i] - fy * si[i])
                                total += w
                                for ch in 0..<k { v[ch] += w * d[i * k + ch] }
                            }
                            for ch in 0..<k { map.set(px, py, ch, v[ch] / total + source(px, py, ch)) }
                        }
                    }
                }
            }
        }
    }

    /// Tìm tâm chấm tím trong mặt phẳng màu CbCr. Toạ độ vào và ra tính theo mặt phẳng này.
    static func locate<T>(near x: Double, _ y: Double, half: Double, in chroma: Bitmap<T>) -> (x: Double, y: Double)? {
        let x0 = max(0, Int(x - half)), x1 = min(chroma.width - 1, Int(x + half))
        let y0 = max(0, Int(y - half)), y1 = min(chroma.height - 1, Int(y + half))
        guard x1 - x0 > 4, y1 - y0 > 4 else { return nil }
        var middle: [Float] = [0, 0]
        for c in 0..<2 {
            var a: [Float] = []
            for py in Swift.stride(from: y0, through: y1, by: 2) {
                for px in Swift.stride(from: x0, through: x1, by: 2) { a.append(chroma.at(px, py, c)) }
            }
            a.sort()
            middle[c] = a[a.count / 2]
        }
        let unit = (Float(T.max) + 1) / 256
        // Màu tím: cả Cb lẫn Cr đều cao hơn nền
        func score(_ px: Int, _ py: Int) -> Float {
            let b = (chroma.at(px, py, 0) - middle[0]) / unit
            let r = (chroma.at(px, py, 1) - middle[1]) / unit
            return b > 0 && r > 0 ? min(b, r) + 0.25 * max(b, r) : 0
        }
        var top: Float = 0
        for py in y0...y1 { for px in x0...x1 { top = max(top, score(px, py)) } }
        guard top > 9 else { return nil }
        var s = 0.0, sx = 0.0, sy = 0.0
        for py in y0...y1 {
            for px in x0...x1 {
                let v = Double(score(px, py))
                if v > Double(top) * 0.5 { s += v; sx += v * Double(px); sy += v * Double(py) }
            }
        }
        return (sx / s, sy / s)
    }
}
