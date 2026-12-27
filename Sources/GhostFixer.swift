import Foundation

/// Bóng của đèn do ánh sáng phản xạ giữa các lớp kính trong ống. Nó là một lớp sáng cộng thêm, có hình của đèn xoay 180°.
/// Độ dài đều chia cho cạnh dài của ảnh.
struct Ghost: Equatable {
    var x: Double          // lệch so với tâm ảnh
    var y: Double
    var edge: [Double]     // bán kính theo góc: a0, a1, b1, a2, b2
    var soft: Double       // độ mềm của mép
    var add: [Float]       // ánh sáng cộng thêm R, G, B (tuyến tính, 0...1)

    @inline(__always)
    func radius(_ c: Double, _ s: Double) -> Double {
        edge[0] + edge[1] * c + edge[2] * s + edge[3] * (c * c - s * s) + edge[4] * 2 * c * s
    }
    var reach: Double { edge[0] + edge[1...].reduce(0) { $0 + abs($1) } + soft * 6 }
}

enum GhostFixer {
    private static let turns = 72
    private static let cosT = (0..<72).map { cos(Double($0) * 2 * .pi / 72) }
    private static let sinT = (0..<72).map { sin(Double($0) * 2 * .pi / 72) }

    static let toLinear: [Float] = (0..<256).map { powf(Float($0) / 255, 2.2) }
    private static let toGamma: [Float] = (0...8192).map { powf(Float($0) / 8192, 1 / 2.2) * 255 }

    // MARK: Tìm

    /// Độ xanh lá trội hơn đỏ và xanh dương, đã làm mượt
    private struct Plane {
        let w: Int, h: Int
        var v: [Float]
        @inline(__always)
        func at(_ x: Double, _ y: Double) -> Float? {
            let i = Int(x.rounded(.down)), j = Int(y.rounded(.down))
            guard i >= 0, j >= 0, i + 1 < w, j + 1 < h else { return nil }
            let a = Float(x) - Float(i), b = Float(y) - Float(j), o = j * w + i
            return (v[o] * (1 - a) + v[o + 1] * a) * (1 - b) + (v[o + w] * (1 - a) + v[o + w + 1] * a) * b
        }
        mutating func smooth(_ r: Int) {
            for _ in 0..<2 {
                var t = v
                for j in 0..<h {
                    var s: Float = 0
                    for i in -r...r { s += v[j * w + min(w - 1, max(0, i))] }
                    for i in 0..<w {
                        t[j * w + i] = s / Float(2 * r + 1)
                        s += v[j * w + min(w - 1, i + r + 1)] - v[j * w + max(0, i - r)]
                    }
                }
                for i in 0..<w {
                    var s: Float = 0
                    for j in -r...r { s += t[min(h - 1, max(0, j)) * w + i] }
                    for j in 0..<h {
                        v[j * w + i] = s / Float(2 * r + 1)
                        s += t[min(h - 1, j + r + 1) * w + i] - t[max(0, j - r) * w + i]
                    }
                }
            }
        }
    }

    private struct Lamp { var x: Double, y: Double, area: Int, radius: [Double] }

    /// Vùng cháy trắng có dáng gọn: bóng đèn, không phải tường sáng hay cửa sổ
    private static func lamps(_ m: Bitmap<UInt8>) -> [Lamp] {
        let w = m.width, h = m.height
        var mark = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let o = y * m.row + x * m.stride
            mark[y * w + x] = min(m.base[o], m.base[o + 1], m.base[o + 2]) >= 236
        } }
        var seen = mark.map { !$0 }, out: [Lamp] = [], stack: [Int] = []
        for start in 0..<w * h where !seen[start] {
            seen[start] = true
            stack = [start]
            var n = 0, sx = 0, sy = 0, x0 = w, x1 = 0, y0 = h, y1 = 0
            while let p = stack.popLast() {
                let x = p % w, y = p / w
                n += 1; sx += x; sy += y
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                if x > 0, !seen[p - 1] { seen[p - 1] = true; stack.append(p - 1) }
                if x < w - 1, !seen[p + 1] { seen[p + 1] = true; stack.append(p + 1) }
                if y > 0, !seen[p - w] { seen[p - w] = true; stack.append(p - w) }
                if y < h - 1, !seen[p + w] { seen[p + w] = true; stack.append(p + w) }
            }
            // Chạm mép khung thì không biết đủ hình của đèn
            guard n > w * h / 5000, n < w * h / 14, x0 > 0, y0 > 0, x1 < w - 1, y1 < h - 1,
                  Double(n) > 0.5 * Double((x1 - x0 + 1) * (y1 - y0 + 1)) else { continue }
            let cx = Double(sx) / Double(n), cy = Double(sy) / Double(n)
            let rays = (0..<turns).map { k -> Double in
                var r = 0.0
                while r < Double(w) {
                    let x = Int((cx + r * cosT[k]).rounded()), y = Int((cy + r * sinT[k]).rounded())
                    if x < 0 || y < 0 || x >= w || y >= h || !mark[y * w + x] { break }
                    r += 0.5
                }
                return max(2, r)
            }
            out.append(Lamp(x: cx, y: cy, area: n, radius: rays))
        }
        return Array(out.sorted { $0.area > $1.area }.prefix(3))
    }

    private static func percentile(_ v: [Float], _ p: Double) -> Float {
        let s = v.sorted()
        return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))]
    }

    /// Chênh lệch qua mép theo từng góc. Lấy mức thấp để vật thể thật cắt ngang không đánh lừa được.
    private static func score(_ g: Plane, _ lamp: Lamp, _ x: Double, _ y: Double, _ k: Double) -> Float {
        var d: [Float] = []
        d.reserveCapacity(turns / 2)
        for t in stride(from: 0, to: turns, by: 2) {
            let r = lamp.radius[(t + turns / 2) % turns] * k, gap = max(2.5, r * 0.09)
            func s(_ q: Double) -> Float? { g.at(x + q * cosT[t], y + q * sinT[t]) }
            guard let a = s(r - gap), let b = s(r - gap * 2), let c = s(r + gap), let e = s(r + gap * 2) else { continue }
            d.append((a + b - c - e) / 2)
        }
        return d.count * 5 < turns / 2 * 3 ? -9 : percentile(d, 0.3)
    }

    private static func search(_ g: Plane, _ lamp: Lamp, _ x0: Double, _ y0: Double, span: Double) -> (v: Float, x: Double, y: Double, k: Double) {
        var best: (v: Float, x: Double, y: Double, k: Double) = (-9, x0, y0, 0.9)
        let size = lamp.radius.reduce(0, +) / Double(turns)
        var step = max(2, size * 0.14), reach = span
        var ks = Array(stride(from: 0.76, through: 1.12, by: 0.09))
        for pass in 0..<3 {
            let from = best
            let bx = pass == 0 ? x0 : from.x, by = pass == 0 ? y0 : from.y
            for k in ks {
                for dy in stride(from: -reach, through: reach, by: step) {
                    for dx in stride(from: -reach, through: reach, by: step) where dx * dx + dy * dy <= reach * reach * 1.3 {
                        let v = score(g, lamp, bx + dx, by + dy, k)
                        if v > best.v { best = (v, bx + dx, by + dy, k) }
                    }
                }
            }
            reach = step
            step = max(0.5, step / 3)
            ks = [-0.045, -0.02, 0, 0.02, 0.045].map { best.k + $0 / Double(pass + 1) }
        }
        return best
    }

    /// Tìm trên bản thu nhỏ RGB, khung ngang gốc của cảm biến. Không chắc thì trả về rỗng.
    static func find(_ m: Bitmap<UInt8>, zoom: Double) -> [Ghost] {
        let all = lamps(m)
        if all.isEmpty { return [] }
        let w = m.width, h = m.height, long = Double(max(w, h))
        var g = Plane(w: w, h: h, v: [Float](repeating: 0, count: w * h))
        for y in 0..<h { for x in 0..<w {
            let o = y * m.row + x * m.stride
            g.v[y * w + x] = Float(m.base[o + 1]) - (Float(m.base[o]) + Float(m.base[o + 2])) / 2
        } }
        g.smooth(max(1, w / 500))
        let z = min(max(zoom, 1), 5)
        // Tâm quang học và tỉ lệ đo từ clip của máy
        let cx = Double(w) / 2 + 0.023 * z * long, cy = Double(h) / 2 - 0.004 * z * long
        let span = min(0.09, max(0.035, 0.028 * z)) * long
        var out: [Ghost] = []
        for lamp in all {
            let dx = (cx - lamp.x) * 1.2, dy = (cy - lamp.y) * 1.15
            let hit = search(g, lamp, cx + dx, cy + dy, span: span)
            if hit.v < 1.6 { continue }
            // Đối chứng: tìm y hệt ở hai chỗ không thể có bóng. Chỗ đó cũng cho điểm cao thì là vân của cảnh.
            let side = max(search(g, lamp, cx - dy, cy + dx, span: span * 0.7).v, search(g, lamp, cx + dy, cy - dx, span: span * 0.7).v)
            if hit.v < side * 1.8 { continue }
            if let ghost = measure(m, g, lamp, hit) { out.append(ghost) }
        }
        return out
    }

    /// Đo đúng đường viền, độ mềm và màu cộng thêm
    private static func measure(_ m: Bitmap<UInt8>, _ g: Plane, _ lamp: Lamp, _ hit: (v: Float, x: Double, y: Double, k: Double)) -> Ghost? {
        let long = Double(max(m.width, m.height))
        let first = (0..<turns).map { lamp.radius[($0 + turns / 2) % turns] * hit.k }
        let size = first.reduce(0, +) / Double(turns)
        // Bên trong phải đều màu; lá cây hay đồ vật xanh thì không đều
        var inner: [Float] = [], jump: [Float] = []
        for t in 0..<turns {
            for q in [0.3, 0.55, 0.8] { if let v = g.at(hit.x + first[t] * q * cosT[t], hit.y + first[t] * q * sinT[t]) { inner.append(v) } }
            if let a = g.at(hit.x + first[t] * 0.86 * cosT[t], hit.y + first[t] * 0.86 * sinT[t]),
               let b = g.at(hit.x + first[t] * 1.16 * cosT[t], hit.y + first[t] * 1.16 * sinT[t]) { jump.append(a - b) }
        }
        let height = percentile(jump, 0.5)
        guard size > long * 0.011, height > 1.8, height < 40, percentile(inner, 0.8) - percentile(inner, 0.2) < height * 1.1 + 1.5 else { return nil }

        // Mép: chỗ độ xanh đi qua nửa chừng, tìm riêng cho từng góc rồi làm khớp một đường cong trơn
        var rim: [(c: Double, s: Double, r: Double)] = []
        for t in 0..<turns {
            var line: [(q: Double, v: Float)] = []
            for q in stride(from: first[t] * 0.68, through: first[t] * 1.36, by: 0.5) {
                if let v = g.at(hit.x + q * cosT[t], hit.y + q * sinT[t]) { line.append((q, v)) }
            }
            guard line.count > 8, line.last!.q > first[t] * 1.2 else { continue }
            let inside = percentile(line.filter { $0.q < first[t] * 0.86 }.map { $0.v }, 0.5)
            let outside = percentile(line.filter { $0.q > first[t] * 1.15 }.map { $0.v }, 0.5)
            guard inside - outside > height * 0.45 else { continue }
            let mid = (inside + outside) / 2
            var found: Double?
            for i in 1..<line.count where line[i - 1].v >= mid && line[i].v < mid {
                let q = line[i - 1].q + 0.5 * Double((line[i - 1].v - mid) / max(0.001, line[i - 1].v - line[i].v))
                if found == nil || abs(q - first[t]) < abs(found! - first[t]) { found = q }
            }
            if let q = found { rim.append((cosT[t], sinT[t], q)) }
        }
        guard rim.count * 2 > turns else { return nil }
        var edge = fitEdge(rim)
        for _ in 0..<2 {
            let off = rim.map { abs($0.r - curve(edge, $0.c, $0.s)) }
            let limit = max(0.8, Double(percentile(off.map(Float.init), 0.5)) * 3)
            let good = zip(rim, off).filter { $0.1 <= limit }.map { $0.0 }
            if good.count * 5 > turns * 2 { edge = fitEdge(good) }
        }

        // Độ mềm: trung bình theo khoảng cách tới mép
        var sum = [Float](repeating: 0, count: 33), cnt = sum
        for t in 0..<turns { for i in 0..<33 {
            let q = curve(edge, cosT[t], sinT[t]) + Double(i - 16) * 0.5
            if let v = g.at(hit.x + q * cosT[t], hit.y + q * sinT[t]) { sum[i] += v; cnt[i] += 1 }
        } }
        let bar = zip(sum, cnt).map { $1 > 0 ? $0 / $1 : 0 }
        let top = (bar[0] + bar[1] + bar[2]) / 3, bottom = (bar[30] + bar[31] + bar[32]) / 3
        var soft = 1.0, error = Float.infinity
        for s in stride(from: 0.4, through: 3.6, by: 0.2) {
            var e: Float = 0
            for i in 0..<33 { let w = Float(1 / (1 + exp(Double(i - 16) * 0.5 / s))); e += powf(bottom + (top - bottom) * w - bar[i], 2) }
            if e < error { error = e; soft = s }
        }
        // Bản đo đã làm mượt nên mép thật sắc hơn
        let blurred = Double(max(1, m.width / 500)) * 0.5
        soft = max(0.3, sqrt(max(0, soft * soft - blurred * blurred)))

        // Màu cộng thêm, tính trên ánh sáng tuyến tính
        var diff: [[Float]] = [[], [], []]
        for t in 0..<turns {
            let r = curve(edge, cosT[t], sinT[t]), gap = soft * 3 + 2
            for c in 0..<3 {
                func s(_ q: Double) -> Float? {
                    let x = Int((hit.x + q * cosT[t]).rounded()), y = Int((hit.y + q * sinT[t]).rounded())
                    guard x > 0, y > 0, x < m.width - 1, y < m.height - 1 else { return nil }
                    var v: Float = 0
                    for j in -1...1 { for i in -1...1 { v += toLinear[Int(m.base[(y + j) * m.row + (x + i) * m.stride + c])] } }
                    return v / 9
                }
                if let a = s(r - gap), let b = s(r - gap - 2), let e = s(r + gap), let f = s(r + gap + 2) { diff[c].append((a + b - e - f) / 2) }
            }
        }
        guard diff[1].count * 2 > turns else { return nil }
        let add = diff.map { max(0, percentile($0, 0.5)) }
        guard add[1] > 0.002, add[1] >= add[0], add[1] >= add[2] * 0.9, add[0] > add[1] * 0.12, add[2] > add[1] * 0.1 else { return nil }
        // Hình của bóng phải giống hình của đèn
        let shape = (0..<turns).reduce(0.0) { $0 + abs(curve(edge, cosT[$1], sinT[$1]) - first[$1]) } / Double(turns)
        guard shape < size * 0.12 else { return nil }
        return Ghost(x: (hit.x + 0.5 - Double(m.width) / 2) / long, y: (hit.y + 0.5 - Double(m.height) / 2) / long,
                     edge: edge.map { $0 / long }, soft: soft / long, add: add)
    }

    @inline(__always)
    private static func curve(_ e: [Double], _ c: Double, _ s: Double) -> Double { e[0] + e[1] * c + e[2] * s + e[3] * (c * c - s * s) + e[4] * 2 * c * s }

    /// Bình phương tối thiểu với 5 hệ số
    private static func fitEdge(_ p: [(c: Double, s: Double, r: Double)]) -> [Double] {
        var a = [[Double]](repeating: [Double](repeating: 0, count: 6), count: 5)
        for q in p {
            let b = [1, q.c, q.s, q.c * q.c - q.s * q.s, 2 * q.c * q.s]
            for i in 0..<5 { for j in 0..<5 { a[i][j] += b[i] * b[j] }; a[i][5] += b[i] * q.r }
        }
        for i in 0..<5 { a[i][i] += i == 0 ? 0 : 0.5 }   // giữ gần tròn khi thiếu góc
        for i in 0..<5 {
            let top = (i..<5).max { abs(a[$0][i]) < abs(a[$1][i]) }!
            a.swapAt(i, top)
            let d = abs(a[i][i]) < 1e-9 ? 1e-9 : a[i][i]
            for j in i..<6 { a[i][j] /= d }
            for k in 0..<5 where k != i { let f = a[k][i]; for j in i..<6 { a[k][j] -= f * a[i][j] } }
        }
        return a.map { $0[5] }
    }

    // MARK: Trừ

    /// Vùng ảnh cần sửa, tính bằng điểm ảnh
    static func area(_ g: Ghost, width: Int, height: Int) -> (x: Int, y: Int, w: Int, h: Int)? {
        let long = Double(max(width, height)), r = g.reach * long + 2
        let cx = Double(width) / 2 + g.x * long, cy = Double(height) / 2 + g.y * long
        let x0 = max(0, Int(cx - r)), y0 = max(0, Int(cy - r)), x1 = min(width, Int(cx + r) + 1), y1 = min(height, Int(cy + r) + 1)
        return x1 - x0 > 2 && y1 - y0 > 2 ? (x0, y0, x1 - x0, y1 - y0) : nil
    }

    /// `m` là mảnh cắt từ ảnh lớn (width × height), góc trên trái ở (x0, y0)
    static func remove(_ g: Ghost, in m: Bitmap<UInt8>, x0: Int, y0: Int, width: Int, height: Int) {
        let long = Double(max(width, height)), soft = g.soft * long
        let cx = Double(width) / 2 + g.x * long - 0.5, cy = Double(height) / 2 + g.y * long - 0.5
        for y in 0..<m.height { for x in 0..<m.width {
            let dx = Double(x + x0) - cx, dy = Double(y + y0) - cy, d = max(0.001, (dx * dx + dy * dy).squareRoot())
            let off = (d - g.radius(dx / d, dy / d) * long) / soft
            if off > 8 { continue }
            let k = off < -8 ? 1 : Float(1 / (1 + exp(off)))
            let o = y * m.row + x * m.stride
            for c in 0..<3 {
                let old = m.base[o + c], v = toLinear[Int(old)]
                // Chỗ rất tối chỉ trừ tới 85% để không thủng thành màu đen
                let now = max(v * 0.15, v - g.add[c] * k)
                m.base[o + c] = UInt8(min(255, max(0, toGamma[Int(now * 8192 + 0.5)].rounded())))
            }
        } }
    }
}
