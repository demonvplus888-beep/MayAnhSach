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
// Chống cháy đèn: máy ảnh giả có độ trễ 0,25 giây
do {
    /// (phần diện tích, độ sáng thật; 1 là vừa chạm cháy trắng)
    /// Tín hiệu HLG, trắng thường (1) nằm ở 0,75
    func hlg(_ x: Float) -> Float { let e = x * 0.265; return e <= 1 / 12 ? sqrtf(3 * e) : min(1, 0.17883277 * logf(12 * e - 0.28466892) + 0.55991073) }
    func run(_ scene: @escaping (Double) -> [(Float, Float)], seconds: Double, hdr: Bool = false) -> (log: [Float], clip: Float) {
        var g = ExposureGuard(), real: Float = 0, log: [Float] = [], clip: Float = 0
        let dt = 4.0 / 30
        for i in 0..<Int(seconds / dt) {
            let parts = scene(Double(i) * dt)
            let v = parts.map { ($0.0, hdr ? hlg($0.1 * powf(2, real)) : min(1, powf($0.1 * powf(2, real), 1 / 2.2))) }
            clip = v.filter { $0.1 >= (hdr ? Clip.hdrFull : Clip.full) }.reduce(0) { $0 + $1.0 }
            let near = v.filter { $0.1 >= (hdr ? Clip.hdrNear : Clip.near) }.reduce(0) { $0 + $1.0 }
            let mid = v.max { $0.0 < $1.0 }!.1
            let want = g.step(Light(clipped: clip, near: near, middle: mid, hdr: hdr), dt: Float(dt))
            real += (want - real) * Float(1 - exp(-dt / 0.25))
            log.append(want)
        }
        return (log, clip)
    }
    let day = run({ _ in [(0.9, 0.25), (0.1, 0.6)] }, seconds: 10)
    check(day.log.allSatisfy { $0 == 0 }, "Chống cháy: cảnh bình thường không bị làm tối")
    let window = run({ _ in [(0.88, 0.2), (0.12, 1.9)] }, seconds: 12)
    check(window.clip < 0.012 && window.log.last! > -1.6, "Chống cháy: cửa sổ sáng hết cháy, hạ \(String(format: "%.1f", -window.log.last!)) EV")
    let tail = window.log.suffix(20)
    check(tail.max()! - tail.min()! < 0.1, "Chống cháy: ánh sáng đứng yên, không chập chờn")
    check(zip(window.log, window.log.dropFirst()).allSatisfy { abs($0 - $1) < 0.21 }, "Chống cháy: chuyển sáng từ từ, không giật")
    let lamp = run({ _ in [(0.98, 0.05), (0.02, 60)] }, seconds: 12)
    check(lamp.log.last! >= -0.85 && lamp.log.last! < -0.5, "Chống cháy: bóng đèn chói chỉ hạ \(String(format: "%.1f", -lamp.log.last!)) EV, không làm tối cả hình")
    // Đúng cảnh trong clip thật: đèn chỉ chiếm 0,4% khung hình
    let tiny = run({ _ in [(0.996, 0.3), (0.004, 60)] }, seconds: 12)
    check(tiny.log.last! < -0.45 && tiny.log.last! > -0.75, "Chống cháy: đèn nhỏ 0,4% khung hình cũng hạ \(String(format: "%.2f", -tiny.log.last!)) EV")
    let tinyHDR = run({ _ in [(0.996, 0.75), (0.004, 60)] }, seconds: 12, hdr: true)
    check(tinyHDR.log.last! < -0.25 && tinyHDR.log.last! > -0.61, "Chống cháy HDR: trần nhà có đèn nhỏ hạ \(String(format: "%.2f", -tinyHDR.log.last!)) EV")
    let laptop = run({ _ in [(0.5, 0.45), (0.4, 0.3), (0.1, 2.1)] }, seconds: 12, hdr: true)
    check(laptop.log.last! > -0.61, "Chống cháy HDR: màn hình laptop không bị kéo tối, hạ \(String(format: "%.2f", -laptop.log.last!)) EV")
    let dayHDR = run({ _ in [(0.6, 0.3), (0.4, 0.6)] }, seconds: 10, hdr: true)
    check(dayHDR.log.allSatisfy { $0 == 0 }, "Chống cháy HDR: cảnh bình thường không bị làm tối")
    for q in [tiny, tinyHDR, laptop] {
        let t = q.log.suffix(25)
        check(t.max()! - t.min()! < 0.1, "Chống cháy: đứng yên thì không chập chờn, dao động \(String(format: "%.2f", t.max()! - t.min()!)) EV")
    }
    // Khung hình tới trễ 1 giây, như khi chống rung mạnh: không được hạ quá tay
    func lagged(_ lag: Double, naive: Bool) -> Float {
        var g = ExposureGuard(), past: [(Double, Float)] = [(-9, 0)], low: Float = 0, t = 0.0
        while t < 12 {
            let taken = t - lag, real = past.last { $0.0 <= taken }!.1
            if taken > 0, naive ? Int(t * 30) % 4 == 0 : g.wants(taken) {
                let v: [(Float, Float)] = [(0.5, 0.45), (0.4, 0.3), (0.1, 5)].map { ($0.0, hlg($0.1 * powf(2, real))) }
                let l = Light(clipped: v.filter { $0.1 >= Clip.hdrFull }.reduce(0) { $0 + $1.0 }, near: v.filter { $0.1 >= Clip.hdrNear }.reduce(0) { $0 + $1.0 }, middle: v[0].1, hdr: true)
                let b = naive ? g.step(l, dt: 0.13) : g.look(l, taken: taken, clock: t)
                past.append((t, b)); low = min(low, b)
            }
            t += 1 / 30.0
        }
        return low
    }
    let old = lagged(1, naive: true), now = lagged(1, naive: false), ideal = lagged(0.03, naive: false)
    check(now > ideal - 0.3, "Chống cháy khi hình trễ 1 giây: hạ \(String(format: "%.2f", -now)) EV, không trễ là \(String(format: "%.2f", -ideal)), cách cũ \(String(format: "%.2f", -old))")
    let leave = run({ $0 < 6 ? [(0.88, 0.2), (0.12, 1.9)] : [(0.9, 0.2), (0.1, 0.4)] }, seconds: 14)
    check(leave.log.last! == 0, "Chống cháy: hết đèn thì trả lại độ sáng")
}
// Bản cũ học từ tường rồi áp sang màn hình có chữ, tạo đốm trắng. Bản mới không nhớ gì giữa các cảnh.
do {
    let w = 1920, h = 1080, halo = Halo(x: -0.0763, y: -0.2023)
    let cx = Double(w) / 2 + halo.x * Double(w), cy = Double(h) / 2 + halo.y * Double(w), s = halo.span * Double(w)
    let f = Fake<UInt8>(w, h, noise: 0)
    var clean = [Double](repeating: 0, count: w * h)
    for j in 0..<h { for i in 0..<w {
        clean[j * w + i] = (j / 9) % 2 == 0 && (i * 7 + j * 3) % 11 < 5 ? 120 : 205
        let d = Double(HaloFixer.dark(Float(hypot(Double(i) - cx, Double(j) - cy) / s)))
        f.put(&f.y[j * (w + 32) + i], clean[j * w + i] * (1 - d))
    } }
    HaloFixer.fix(YUVRegion(f.layers, black: 0)!, halo: halo, zoom: 1, track: false)
    var worst = 0.0
    for b in Swift.stride(from: Int(cy - s), to: Int(cy + s), by: 18) { for a in Swift.stride(from: Int(cx - s), to: Int(cx + s), by: 18) {
        var e = 0.0
        for j in b..<b + 18 { for i in a..<a + 18 { e += Double(f.y[j * (w + 32) + i]) - clean[j * w + i] } }
        worst = max(worst, abs(e / 324))
    } }
    check(worst < 4, "Màn hình có chữ: không còn đốm trắng, lệch lớn nhất \(String(format: "%.1f", worst))/255")
}
check(Space.canStart(video: true, prores: false, freeMB: 5000) && !Space.canStart(video: true, prores: false, freeMB: 900)
      && !Space.canStart(video: true, prores: true, freeMB: 5000) && Space.mustStop(prores: false, freeMB: 500) && !Space.mustStop(prores: false, freeMB: 900),
      "Dung lượng: chặn quay khi sắp đầy, tự dừng trước khi hết")
// Kho lưu: ghi, đọc lại, cứu file khi mất thông tin
do {
    for s in Vault.all() { Vault.remove(s.id) }
    let shot = Vault.append(Data([1, 2, 3]), to: Shot(kind: .night, zoom: 3))!
    let two = Vault.append(Data([4]), to: shot)!
    check(Vault.load(two.id)?.files.count == 2 && Vault.load(two.id)?.zoom == 3, "Kho lưu: ghi và đọc lại đủ file")
    try? FileManager.default.removeItem(at: Vault.url(two, "info.json"))
    check(Vault.all().first?.files == ["goc-0.heic"], "Kho lưu: mất file thông tin vẫn cứu được ảnh")
    Vault.remove(two.id)
    check(Vault.all().isEmpty, "Kho lưu: xoá sạch sau khi lưu xong")
}
// Bộ lọc màu
do {
    var gray: Float = 0, bad = 0, over = 0
    for st in Style.allCases { for hlg in [false, true] {
        var last: Float = -1
        for i in 0...200 {
            let x = Float(i) / 200, v = st.apply(SIMD3<Float>(repeating: x), hlg: hlg, amount: 1), y = (v * SIMD3<Float>(0.2126, 0.7152, 0.0722)).sum()
            if y < last - 0.0005 { bad += 1 }
            last = y
            if v.max() > 1 || v.min() < 0 { over += 1 }
            if [.vivid, .dramatic, .mono, .silver, .noir].contains(st) { gray = max(gray, v.max() - v.min()) }
        }
    } }
    check(bad == 0 && over == 0, "Bộ lọc: chuyển sáng luôn tăng đều, không bị vằn")
    check(gray < 0.002, "Bộ lọc: màu xám không bị ám màu")
    let red = SIMD3<Float>(0.7, 0.3, 0.25)
    check([Style.mono, .silver, .noir].allSatisfy { let v = $0.apply(red, hlg: false, amount: 1); return v.max() - v.min() < 0.001 }, "Bộ lọc: ba kiểu đen trắng không còn màu")
    let warm = Style.vividWarm.apply(SIMD3(0.5, 0.5, 0.5), hlg: false, amount: 1), cool = Style.vividCool.apply(SIMD3(0.5, 0.5, 0.5), hlg: false, amount: 1)
    check(warm.x > warm.z + 0.03 && cool.z > cool.x + 0.03, "Bộ lọc: ấm ngả vàng, lạnh ngả xanh")
    check(Style.noir.apply(red, hlg: false, amount: 0) == red && Style.none.apply(red, hlg: true, amount: 1) == red, "Bộ lọc: kéo về 0 thì giữ nguyên màu gốc")
    let top = SIMD3<Float>(0.95, 0.95, 0.95)
    check(abs(Style.dramatic.apply(top, hlg: true, amount: 1).y - 0.95) < 0.002, "Bộ lọc HDR: vùng sáng hơn trắng được giữ nguyên")
}
// Bóng đèn
do {
    let w = 1008, h = 756
    func scene(_ lamp: Bool, _ ghost: Bool, seed: UInt64 = 3) -> [UInt8] {
        var g = Rng(s: seed), px = [UInt8](repeating: 0, count: w * h * 3)
        let lx = 280.0, ly = 330.0, R = 60.0
        let gx = 504 + 0.069 * 1008 + (504 + 0.069 * 1008 - lx) * 1.25, gy = 378 - 0.012 * 1008 + (378 - 0.012 * 1008 - ly) * 1.1
        for y in 0..<h { for x in 0..<w {
            let n = 5 * (g.next() - 0.5), base = [150 - Double(x) * 0.05, 132 - Double(x) * 0.05, 104 - Double(x) * 0.04]
            let line = abs(Double(y) - 360 - Double(x) * 0.02) < 1.5 || x % 230 < 2 ? 0.75 : 1.0
            for c in 0..<3 {
                var v = pow((base[c] * line + n) / 255, 2.2)
                if ghost { v += [0.018, 0.042, 0.016][c] / (1 + exp((hypot(Double(x) - gx, Double(y) - gy) - R * 0.92) / 1.2)) }
                if lamp { v += 5 / (1 + exp((hypot(Double(x) - lx, Double(y) - ly) - R) / 0.7)) + 0.12 * exp(-hypot(Double(x) - lx, Double(y) - ly) / 130) }
                px[(y * w + x) * 3 + c] = UInt8(min(255, max(0, pow(min(1, v), 1 / 2.2) * 255)))
            }
        } }
        return px
    }
    func find(_ p: inout [UInt8], fix: Bool) -> [Ghost] {
        p.withUnsafeMutableBufferPointer { q in
            let m = Bitmap<UInt8>(base: q.baseAddress!, width: w, height: h, row: w * 3, stride: 3, channels: 3)
            let g = GhostFixer.find(m, zoom: 3)
            if fix { for e in g { if let r = GhostFixer.area(e, width: w, height: h) {
                GhostFixer.remove(e, in: Bitmap(base: q.baseAddress! + (r.y * w + r.x) * 3, width: r.w, height: r.h, row: w * 3, stride: 3, channels: 3), x0: r.x, y0: r.y, width: w, height: h)
            } } }
            return g
        }
    }
    var dirty = scene(true, true)
    let clean = scene(true, false), before = dirty
    let g = find(&dirty, fix: true)
    check(g.count == 1, "Bóng đèn: tìm đúng một bóng")
    func gap(_ a: [UInt8]) -> Double {
        var s = 0.0, n = 0.0
        for i in 0..<w * h * 3 where abs(Int(before[i]) - Int(clean[i])) > 6 { s += abs(Double(a[i]) - Double(clean[i])); n += 1 }
        return s / max(1, n)
    }
    check(gap(dirty) < gap(before) * 0.15, "Bóng đèn: lệch màu từ \(String(format: "%.1f", gap(before))) xuống \(String(format: "%.1f", gap(dirty))) trên thang 255")
    var none = 0
    for seed in 1...6 { var a = scene(true, false, seed: UInt64(seed)); none += find(&a, fix: false).count; var b = scene(false, true, seed: UInt64(seed)); none += find(&b, fix: false).count }
    check(none == 0, "Bóng đèn: cảnh không có bóng thì không đụng vào")
}
// File của bản cũ thiếu các mục mới vẫn phải mở được
do {
    let old = "{\"lift\":0.1,\"sharpen\":0.5}".data(using: .utf8)!
    let l = try? JSONDecoder().decode(Look.self, from: old)
    check(l?.sharpen == 0.5 && l?.filter == Style.none, "Kho lưu: đọc được file của bản cũ")
}
print(failed == 0 ? "TẤT CẢ ĐẠT" : "\(failed) MỤC HỎNG")
exit(failed == 0 ? 0 : 1)
