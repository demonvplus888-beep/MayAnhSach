// Kiểm tra thuật toán: swiftc -O -wmo Sources/Healer.swift Tests/main.swift -o t && ./t
import Foundation

var failed = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "ĐẠT " : "HỎNG", name); if !ok { failed += 1 } }

struct Rng { var s: UInt64; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 33) / Double(1 << 31) } }

/// Khung hình giả: nền chuyển màu, vân, một đường viền chéo.
final class Fake<T: FixedWidthInteger & UnsignedInteger> {
    let w: Int, h: Int, pad: Int, y: UnsafeMutablePointer<T>, c: UnsafeMutablePointer<T>, unit: Double
    init(_ w: Int, _ h: Int, noise: Double, shift: Int = 0, seed: UInt64 = 1) {
        self.w = w; self.h = h; pad = 32
        unit = Double(T.max) > 256 ? 256 : 1
        y = .allocate(capacity: (w + 32) * h); c = .allocate(capacity: (w + 32) * h / 2)
        y.initialize(repeating: 0, count: (w + 32) * h); c.initialize(repeating: 0, count: (w + 32) * h / 2)
        var g = Rng(s: seed)
        for j in 0..<h { for i in 0..<w {
            let u = i + shift
            let edge = u * 2 + j > w + h / 2 ? 40.0 : 0
            put(&y[j * (w + 32) + i], 90 + 40 * Double(j) / Double(h) + edge + 5 * sin(Double(u) / 7) + noise * (g.next() - 0.5))
        } }
        for j in 0..<h / 2 { for i in 0..<w / 2 {
            put(&c[j * (w + 32) + i * 2], 110 + noise * 0.3 * (g.next() - 0.5))
            put(&c[j * (w + 32) + i * 2 + 1], 135 + 6 * Double(j) / Double(h / 2) + noise * 0.3 * (g.next() - 0.5))
        } }
    }
    func put(_ p: inout T, _ v: Double) { let q = unit == 1 ? v.rounded() : (v * 4).rounded() * 64; p = T(max(0, min(Double(T.max), q))) }
    var layers: [Layer<T>] {
        let s: Float = unit == 1 ? 1 : 64
        return [Layer(map: Bitmap(base: y, width: w, height: h, row: w + 32, stride: 1, channels: 1, step: s), scale: 1),
                Layer(map: Bitmap(base: c, width: w / 2, height: h / 2, row: w + 32, stride: 2, channels: 2, step: s), scale: 2)]
    }
    func dot(_ cx: Int, _ cy: Int, _ r: Int) {
        for j in max(0, cy - r)..<min(h, cy + r + 1) { for i in max(0, cx - r)..<min(w, cx + r + 1) where (i - cx) * (i - cx) + (j - cy) * (j - cy) <= r * r {
            put(&y[j * (w + 32) + i], 75)
            put(&c[j / 2 * (w + 32) + i / 2 * 2], 170); put(&c[j / 2 * (w + 32) + i / 2 * 2 + 1], 172)
        } }
    }
    func copy() -> ([T], [T]) { (Array(UnsafeBufferPointer(start: y, count: (w + 32) * h)), Array(UnsafeBufferPointer(start: c, count: (w + 32) * h / 2))) }
    deinit { y.deallocate(); c.deallocate() }
}

func run<T>(_ type: T.Type, _ name: String, _ w: Int, _ h: Int) where T: FixedWidthInteger & UnsignedInteger {
    let spot = Spot(x: -0.073, y: -0.219)
    let f = Fake<T>(w, h, noise: 4)
    let clean = f.copy()
    let c = Healer.circle(spot, width: w, height: h, zoom: 1)
    f.dot(c.x, c.y, c.r * 6 / 10)
    let dirty = f.copy()
    // Tìm chấm khi vị trí ban đầu lệch 3%
    let m = f.layers[1].map, long = Double(m.width)
    let hit = Healer.locate(near: Double(c.x) / 2 + long * 0.02, Double(c.y) / 2 - long * 0.02, half: long * 0.045, in: m)
    check(hit != nil && hypot(hit!.x * 2 - Double(c.x), hit!.y * 2 - Double(c.y)) < 3, "\(name): tự tìm đúng tâm chấm")
    let t = Date()
    let rounds = 20
    for _ in 0..<rounds { Healer.healAll([spot], in: f.layers, zoom: 1, memory: HealMemory()) }
    let ms = Date().timeIntervalSince(t) * 1000 / Double(rounds)
    let done = f.copy()
    var err = 0.0, cnt = 0.0, outside = 0
    for j in 0..<h { for i in 0..<w {
        let k = j * (w + 32) + i
        if (i - c.x) * (i - c.x) + (j - c.y) * (j - c.y) < c.r * c.r { let e = (Double(done.0[k]) - Double(clean.0[k])) / f.unit; err += e * e; cnt += 1 }
        else if done.0[k] != dirty.0[k] { outside += 1 }
    } }
    var cerr = 0.0
    for k in 0..<done.1.count { cerr = max(cerr, abs(Double(done.1[k]) - Double(clean.1[k])) / f.unit) }
    check((err / cnt).squareRoot() < 6, "\(name): vùng vá giống nền gốc, lệch \(String(format: "%.1f", (err / cnt).squareRoot()))/255")
    check(cerr < 8, "\(name): không còn màu tím, lệch màu lớn nhất \(String(format: "%.1f", cerr))/255")
    check(outside == 0, "\(name): không đụng tới điểm ảnh ngoài vùng chấm")
    if T.max > 255 { check(done.0.allSatisfy { $0 % 64 == 0 }, "\(name): giữ đúng dữ liệu 10 bit") }
    print("      \(name): \(String(format: "%.2f", ms)) ms mỗi khung hình trên máy thử")
}
run(UInt8.self, "1080p", 1920, 1080)
run(UInt8.self, "4K", 3840, 2160)
run(UInt16.self, "4K HDR 10 bit", 3840, 2160)
run(UInt8.self, "Khung ngắm 4:3", 1440, 1080)

// Chấm ở mép, nhiều chấm sát nhau, zoom ra ngoài khung
do {
    let f = Fake<UInt8>(640, 480, noise: 2)
    let list = [Spot(x: -0.5, y: -0.375), Spot(x: 0.499, y: 0.374), Spot(x: 0, y: 0), Spot(x: 0.02, y: 0), Spot(x: 0, y: 0, r: 0.04), Spot(x: 0.9, y: 0.9)]
    for z in [1.0, 1.7, 5, 15] { Healer.healAll(list, in: f.layers, zoom: z) }
    check(true, "Chấm ở mép, chồng nhau và zoom lớn không làm văng app")
}
// Zoom số: vị trí chấm dời đúng theo tâm
do {
    let a = Healer.circle(Spot(x: 0.1, y: -0.05), width: 4032, height: 3024, zoom: 1)
    let b = Healer.circle(Spot(x: 0.1, y: -0.05), width: 4032, height: 3024, zoom: 2)
    check(b.x - 2016 == 2 * (a.x - 2016) || abs(b.x - 2016 - 2 * (a.x - 2016)) <= 1, "Zoom số dời đúng vị trí chấm")
}
// Nền không có chấm thì không báo nhầm
do {
    let f = Fake<UInt8>(1920, 1080, noise: 6)
    check(Healer.locate(near: 400, 200, half: 45, in: f.layers[1].map) == nil, "Không có chấm thì không báo nhầm")
}
// Video: cảnh trôi dần, vùng vá không nhấp nháy
do {
    func flicker(_ m: HealMemory?) -> Int {
        var last = -2, jumps = 0
        let probe = HealMemory()
        for s in 0..<40 {
            let f = Fake<UInt8>(960, 540, noise: 6, shift: s, seed: UInt64(s + 1))
            let use = m ?? HealMemory()
            Healer.healAll([Spot(x: 0.1, y: 0.05, r: 0.02)], in: f.layers, zoom: 1, memory: use)
            probe.choice = use.choice
            if last != -2, probe.choice[0] != last { jumps += 1 }
            last = probe.choice[0] ?? -1
        }
        return jumps
    }
    let without = flicker(nil), with = flicker(HealMemory())
    check(with <= without / 3, "Video đỡ nhấp nháy: đổi vùng vá \(without) lần xuống \(with) lần trong 40 khung")
}
// Phần dán kết quả AI: dù AI trả về lệch màu, viền vẫn liền
do {
    let w = 512, h = 512
    let truth: (Int, Int, Int) -> Float = { x, y, c in Float(60 + 30 * c) + Float(x) / 8 + 8 * sin(Float(y) / 9) }
    let p = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h * 4)
    defer { p.deallocate() }
    let map = Bitmap<UInt8>(base: p, width: w, height: h, row: w * 4, stride: 4, channels: 3)
    let c = Circle2(x: 250, y: 260, r: 44)
    for y in 0..<h { for x in 0..<w { p[(y * w + x) * 4 + 3] = 255; for k in 0..<3 { map.set(x, y, k, hypot(Double(x - 250), Double(y - 260)) < 35 ? 255 : truth(x, y, k)) } } }
    Healer.paste(c, in: map) { x, y, k in truth(x, y, k) + 25 }
    var worst: Float = 0
    for y in 0..<h { for x in 0..<w { for k in 0..<3 { worst = max(worst, abs(map.at(x, y, k) - truth(x, y, k))) } } }
    check(worst < 3, "Dán kết quả AI liền viền, lệch lớn nhất \(worst)/255")
}
// Quầng tối mờ: nền phẳng, nền có cạnh, nền nhiều vân
func haloTest<T>(_ type: T.Type, _ name: String, _ w: Int, _ h: Int, edge: Bool, texture: Double) where T: FixedWidthInteger & UnsignedInteger {
    let halo = Halo(x: -0.076, y: -0.2), long = Double(max(w, h)), unit: Double = T.max > 255 ? 256 : 1
    // Vị trí và độ đậm thật lệch một chút so với giá trị đặt sẵn, giống ngoài đời
    let cx = Double(w) / 2 + (halo.x + (edge || texture > 0 ? 0 : 0.004)) * long, cy = Double(h) / 2 + (halo.y - (edge || texture > 0 ? 0 : 0.003)) * long, s = halo.span * long
    let memory = HaloMemory()
    var state = halo, ms = 0.0, before = 0.0, after = 0.0
    for round in 0..<40 {
        let f = Fake<T>(w, h, noise: 0, seed: 1)
        var g = Rng(s: UInt64(round + 5))
        let shift = texture > 0 ? round * 9 : 0
        var clean = [Double](repeating: 0, count: w * h)
        for j in 0..<h { for i in 0..<w {
            let wall = 150.0 + 20 * Double(i) / Double(w)
            var v = edge && Double(j) > cy + s * 0.5 + Double(i) * 0.1 - cx * 0.1 ? 70 : wall
            if texture > 0 { v += texture * sin(Double(i + shift) / 11) * cos(Double(j + shift) / 13) }
            clean[j * w + i] = v
            let d = Double(HaloFixer.dark(Float(hypot(Double(i) - cx, Double(j) - cy) / s))) * 0.9
            f.put(&f.y[j * (w + 32) + i], v * (1 - d) + 1.5 * (g.next() - 0.5))
        } }
        for j in 0..<h / 2 { for i in 0..<w / 2 { f.put(&f.c[j * (w + 32) + i * 2], 118); f.put(&f.c[j * (w + 32) + i * 2 + 1], 134) } }
        func error() -> Double {
            // Sai lệch trung bình theo ô 8×8 trong quầng: đúng thứ mắt nhìn thấy
            var worst = 0.0
            for b in Swift.stride(from: Int(cy - s), to: Int(cy + s), by: 8) { for a in Swift.stride(from: Int(cx - s), to: Int(cx + s), by: 8) {
                var e = 0.0
                for j in b..<b + 8 { for i in a..<a + 8 { e += Double(f.y[j * (w + 32) + i]) / unit - clean[j * w + i] } }
                worst = max(worst, abs(e / 64))
            } }
            return worst
        }
        if round == 39 { before = error() }
        let t = Date()
        if let seen = HaloFixer.fix(YUVRegion(f.layers, black: 0)!, halo: state, zoom: 1, memory: memory, track: round % 8 == 0) {
            state.x += (seen.x - state.x) * 0.4; state.y += (seen.y - state.y) * 0.4; state.strength += (seen.strength - state.strength) * 0.3
        }
        ms += Date().timeIntervalSince(t) * 1000 / 40
        if round == 39 { after = error() }
    }
    check(after < (texture > 0 ? 5 : 1.5), "\(name): quầng tối từ \(String(format: "%.1f", before)) xuống \(String(format: "%.1f", after)) trên thang 255, \(String(format: "%.1f", ms)) ms")
}
haloTest(UInt8.self, "Tường trơn 1080p", 1920, 1080, edge: false, texture: 0)
haloTest(UInt8.self, "Tường có cạnh gạch 1080p", 1920, 1080, edge: true, texture: 0)
haloTest(UInt8.self, "Cảnh nhiều vân 1080p", 1920, 1080, edge: false, texture: 30)
haloTest(UInt16.self, "Tường trơn 4K HDR", 3840, 2160, edge: false, texture: 0)
print(failed == 0 ? "TẤT CẢ ĐẠT" : "\(failed) MỤC HỎNG")
exit(failed == 0 ? 0 : 1)
