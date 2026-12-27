import AVFoundation
import Foundation

/// Các bài thử không mất file. Máy build gọi app với từng cờ, có lần tắt app đột ngột ở giữa.
enum SelfTest {
    private static func log(_ ok: Bool, _ text: String) { NSLog("SELFTEST %@ %@", ok ? "OK" : "FAIL", text) }

    /// Số lần thư viện Ảnh báo đã nhận. Tests/simulator.sh đếm lại độc lập trong thư viện của máy.
    private static var received = 0

    static func runIfAsked() async -> Bool {
        let args = ProcessInfo.processInfo.arguments
        guard let name = args.first(where: { $0.hasPrefix("--t-") }) else { return false }
        Saver.shared.onEvent = { e in
            switch e {
            case .saved: received += 1; NSLog("ONE SAVED %d", received)
            case .kept(let p): NSLog("KEPT %@", p.text)
            case .pending: break
            }
        }
        await Task.detached {
            switch name {
            case "--t-stress": await stress()
            case "--t-kill-video": await filmForever()
            case "--t-recover-video": await recoverVideo()
            case "--t-kill-photo": await seedPhotos()
            case "--t-recover-photo": await recoverPhotos()
            case "--t-denied": await denied()
            case "--t-allowed": await allowed()
            case "--t-long": await long()
            default: break
            }
        }.value
        NSLog("SELFTEST DONE")
        return true
    }

    /// 100 ảnh và 20 video dồn liên tục, thêm một video hỏng nằm giữa
    private static func stress() async {
        for s in Vault.all() { Vault.remove(s.id) }
        var broken = Shot(kind: .video, files: ["video.mov"])
        broken.attempts = 2
        Vault.write(broken)
        try? Data(repeating: 7, count: 9000).write(to: Vault.url(broken, "video.mov"))
        let kinds = (0..<4).compactMap { PipelineTest.photo(shift: $0 * 3) }
        guard kinds.count == 4 else { log(false, "Không tạo được ảnh thử"); return }
        var stored = 0, filmed = 0
        for i in 0..<100 {
            let night = i % 25 == 24, tele = i % 20 == 0
            var shot = Shot(kind: night ? .night : .photo, flaws: tele ? PipelineTest.flaws : Flaws())
            if i % 5 == 1 { shot.look = Look(lift: 0.2, sharpen: 0.5) }
            for d in night ? kinds : [kinds[i % 4]] { shot = Vault.append(d, to: shot) ?? shot }
            if !shot.files.isEmpty { stored += 1 }
            Saver.shared.add(shot.id)
            if i % 7 == 0 { Saver.shared.retryAll() }   // như khi người dùng thoát ra rồi vào lại
            if i % 5 == 4 {
                let clip = Shot(kind: .video, files: ["video.mov"])
                Vault.write(clip)
                if await PipelineTest.movie(hdr: i % 10 == 9, slow: 1, to: Vault.url(clip, "video.mov"), frames: 15) != nil { filmed += 1 }
                Saver.shared.add(clip.id)
            }
        }
        Saver.shared.retryAll()
        await Saver.shared.finishAll()
        log(stored == 100 && filmed == 20, "Dồn liên tục: ghi xuống máy \(stored) ảnh, \(filmed) video")
        log(Vault.all().isEmpty, "Dồn liên tục: kho tạm còn \(Vault.all().count) file")
        let aside = Vault.root.deletingLastPathComponent().appendingPathComponent("Khong mo duoc/\(broken.id)/video.mov")
        log(FileManager.default.fileExists(atPath: aside.path), "Video hỏng được giữ riêng, không làm kẹt file khác")
    }

    /// Quay theo thời gian thật cho tới khi bị tắt
    private static func filmForever() async {
        for s in Vault.all() { Vault.remove(s.id) }
        let shot = Shot(kind: .video, files: ["video.mov"])
        Vault.write(shot)
        guard let r = try? Recorder(url: Vault.url(shot, "video.mov"), width: 1920, height: 1080, angle: 90, fps: 30, slow: 1,
                                    hdr: false, prores: false, sound: true) else { log(false, "Không tạo được bộ ghi"); return }
        let start = Date()
        for i in 0..<9000 {
            if let p = PipelineTest.pixels(1920, 1080, hdr: false, level: Int32(60 + i % 120)), let b = PipelineTest.sample(p, index: i, rate: 30) {
                r.appendVideo(b)
            }
            if let a = PipelineTest.tone(index: i) { r.appendAudio(a) }
            if i % 30 == 29 { NSLog("FILMED %d, %d KB, lệch %.1f s", i / 30 + 1, Vault.size(shot) / 1000, Date().timeIntervalSince(start) - Double(i + 1) / 30) }
            let wait = Double(i + 1) / 30 - Date().timeIntervalSince(start)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        }
    }

    /// Bộ nhớ app đang chiếm, MB
    private static func memory() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Int(info.phys_footprint) / 1_048_576 : -1
    }

    /// Quay liền 30 phút theo thời gian thật: đo sáng, đổ bộ lọc, ghi hình và tiếng như khi quay thật
    private static func long() async {
        for s in Vault.all() { Vault.remove(s.id) }
        let minutes = UserDefaults.standard.integer(forKey: "minutes") > 0 ? UserDefaults.standard.integer(forKey: "minutes") : 30
        let shot = Shot(kind: .video, files: ["video.mov"])
        Vault.write(shot)
        guard let r = try? Recorder(url: Vault.url(shot, "video.mov"), width: 1920, height: 1080, angle: 90, fps: 30, slow: 1,
                                    hdr: false, prores: false, sound: true) else { log(false, "Quay dài: không tạo được bộ ghi"); return }
        var failed = false
        r.onFailure = { failed = true }
        let styler = StyleRenderer(), start = Date(), total = minutes * 1800
        var bias = ExposureGuard(), early = 0, peak = 0, late = 0.0
        let looks = Style.allCases
        for i in 0..<total {
            autoreleasepool {
                guard let p = PipelineTest.pixels(1920, 1080, hdr: false, level: Int32(60 + i % 120)), let b = PipelineTest.sample(p, index: i, rate: 30) else { return }
                if i % 4 == 0, let l = PixelAccess.light(p) { _ = bias.step(l, dt: 0.13) }
                r.appendVideo(styler.apply(b, style: looks[(i / 300) % looks.count], amount: 1))
                if let a = PipelineTest.tone(index: i) { r.appendAudio(a) }
            }
            let ahead = Double(i + 1) / 30 - Date().timeIntervalSince(start)
            late = max(late, -ahead)
            if i % 1800 == 1799 {
                let m = memory()
                if i / 1800 == 1 { early = m }
                peak = max(peak, m)
                NSLog("LONG phút %d, RAM %d MB, file %d MB, trễ %.1f s, lỗi bộ lọc %d", i / 1800 + 1, m, Vault.size(shot) / 1_000_000, max(0, -ahead), styler.failures)
            }
            if ahead > 0 { try? await Task.sleep(nanoseconds: UInt64(ahead * 1e9)) }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in r.finish { _ in c.resume() } }
        let info = await Saver.movieInfo(Vault.url(shot, "video.mov"))
        log(!failed && (info?.seconds ?? 0) > Double(minutes * 60) - 2, "Quay dài \(minutes) phút: file dài \(String(format: "%.1f", (info?.seconds ?? 0) / 60)) phút")
        log(peak - early < 60, "Quay dài: RAM phút 2 là \(early) MB, cao nhất \(peak) MB")
        log(styler.failures == 0, "Quay dài: bộ lọc lỗi \(styler.failures) khung")
        Saver.shared.add(shot.id)
        await Saver.shared.finishAll()
        log(Vault.all().isEmpty, "Quay dài: đã lưu vào Ảnh")
    }

    private static func recoverVideo() async {
        guard let s = Vault.all().first(where: { $0.kind == .video }) else { log(false, "Tắt khi đang quay: không thấy file"); return }
        let info = await Saver.movieInfo(Vault.url(s, "video.mov"))
        log((info?.seconds ?? 0) > 5, "Tắt khi đang quay: cứu được \(String(format: "%.1f", info?.seconds ?? 0)) giây")
        let sound = try? await AVURLAsset(url: Vault.url(s, "video.mov")).loadTracks(withMediaType: .audio).first?.load(.timeRange).duration.seconds
        log((sound ?? 0) > 5, "Tắt khi đang quay: cứu được \(String(format: "%.1f", sound ?? 0)) giây tiếng")
        Saver.shared.retryAll()
        await Saver.shared.finishAll()
        log(Vault.all().isEmpty, "Tắt khi đang quay: kho tạm còn \(Vault.all().count) file")
    }

    private static func seedPhotos() async {
        for s in Vault.all() { Vault.remove(s.id) }
        guard let d = PipelineTest.photo(shift: 0) else { return }
        for _ in 0..<10 { _ = Vault.append(d, to: Shot(kind: .photo, flaws: PipelineTest.flaws)) }
        NSLog("SEEDED %d", Vault.all().count)
        Saver.shared.retryAll()
        await Saver.shared.finishAll()
    }

    private static func recoverPhotos() async {
        let left = Vault.all().count
        Saver.shared.retryAll()
        await Saver.shared.finishAll()
        log(left > 0 && Vault.all().isEmpty, "Tắt khi đang xử lý ảnh: còn dở \(left), mở lại đã làm tiếp xong")
    }

    private static func denied() async {
        for s in Vault.all() { Vault.remove(s.id) }
        guard let d = PipelineTest.photo(shift: 0) else { return }
        for _ in 0..<3 { _ = Vault.append(d, to: Shot(kind: .photo)) }
        for _ in 0..<4 { Saver.shared.retryAll(); await Saver.shared.finishAll() }
        let list = Vault.all()
        log(list.count == 3 && list.allSatisfy { $0.attempts == 0 }, "Chưa cho quyền Ảnh: vẫn giữ \(list.count)/3 ảnh")
    }

    private static func allowed() async {
        Saver.shared.retryAll()
        await Saver.shared.finishAll()
        log(Vault.all().isEmpty, "Cho quyền lại: kho tạm còn \(Vault.all().count) file")
    }
}
