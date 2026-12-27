import AVFoundation
import Foundation
import Photos

/// Các bài thử không mất file. Máy build gọi app với từng cờ, có lần tắt app đột ngột ở giữa.
enum SelfTest {
    private static func log(_ ok: Bool, _ text: String) { NSLog("SELFTEST %@ %@", ok ? "OK" : "FAIL", text) }

    private static func library() -> (photos: Int, videos: Int) {
        (PHAsset.fetchAssets(with: .image, options: nil).count, PHAsset.fetchAssets(with: .video, options: nil).count)
    }

    private static func remember() {
        let l = library()
        UserDefaults.standard.set([l.photos, l.videos], forKey: "test.base")
        UserDefaults.standard.synchronize()
    }

    private static func gained() -> (photos: Int, videos: Int) {
        let b = UserDefaults.standard.array(forKey: "test.base") as? [Int] ?? [0, 0]
        let l = library()
        return (l.photos - b[0], l.videos - b[1])
    }

    static func runIfAsked() async -> Bool {
        let args = ProcessInfo.processInfo.arguments
        guard let name = args.first(where: { $0.hasPrefix("--t-") }) else { return false }
        await Task.detached {
            switch name {
            case "--t-stress": await stress()
            case "--t-kill-video": await filmForever()
            case "--t-recover-video": await recoverVideo()
            case "--t-kill-photo": await seedPhotos()
            case "--t-recover-photo": await recoverPhotos()
            case "--t-denied": await denied()
            case "--t-allowed": await allowed()
            default: break
            }
        }.value
        NSLog("SELFTEST DONE")
        return true
    }

    /// 100 ảnh và 20 video dồn liên tục, thêm một video hỏng nằm giữa
    private static func stress() async {
        for s in Vault.all() { Vault.remove(s.id) }
        remember()
        var broken = Shot(kind: .video, files: ["video.mov"])
        broken.attempts = 2
        Vault.write(broken)
        try? Data(repeating: 7, count: 9000).write(to: Vault.url(broken, "video.mov"))
        let kinds = (0..<4).compactMap { PipelineTest.photo(shift: $0 * 3) }
        guard kinds.count == 4 else { log(false, "Không tạo được ảnh thử"); return }
        var stored = 0, filmed = 0
        for i in 0..<100 {
            let night = i % 25 == 24, tele = i % 5 == 0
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
        let g = gained()
        log(stored == 100 && filmed == 20, "Dồn liên tục: ghi xuống máy \(stored) ảnh, \(filmed) video")
        log(g.photos == 100 && g.videos == 20, "Dồn liên tục: thư viện nhận \(g.photos)/100 ảnh, \(g.videos)/20 video")
        log(Vault.all().isEmpty, "Dồn liên tục: kho tạm còn \(Vault.all().count) file")
        let aside = Vault.root.deletingLastPathComponent().appendingPathComponent("Khong mo duoc/\(broken.id)/video.mov")
        log(FileManager.default.fileExists(atPath: aside.path), "Video hỏng được giữ riêng, không làm kẹt file khác")
    }

    /// Quay theo thời gian thật cho tới khi bị tắt
    private static func filmForever() async {
        for s in Vault.all() { Vault.remove(s.id) }
        remember()
        let shot = Shot(kind: .video, files: ["video.mov"])
        Vault.write(shot)
        guard let r = try? Recorder(url: Vault.url(shot, "video.mov"), width: 1920, height: 1080, angle: 90, fps: 30, slow: 1,
                                    hdr: false, prores: false, sound: false) else { log(false, "Không tạo được bộ ghi"); return }
        let start = Date()
        for i in 0..<9000 {
            if let p = PipelineTest.pixels(1920, 1080, hdr: false, level: Int32(60 + i % 120)), let b = PipelineTest.sample(p, index: i, rate: 30) {
                r.appendVideo(b)
            }
            if i % 30 == 29 { NSLog("FILMED %d", i / 30 + 1) }
            let wait = Double(i + 1) / 30 - Date().timeIntervalSince(start)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        }
    }

    private static func recoverVideo() async {
        guard let s = Vault.all().first(where: { $0.kind == .video }) else { log(false, "Tắt khi đang quay: không thấy file"); return }
        let info = await Saver.movieInfo(Vault.url(s, "video.mov"))
        log((info?.seconds ?? 0) > 5, "Tắt khi đang quay: cứu được \(String(format: "%.1f", info?.seconds ?? 0)) giây")
        Saver.shared.retryAll()
        await Saver.shared.finishAll()
        log(gained().videos == 1 && Vault.all().isEmpty, "Tắt khi đang quay: đã lưu vào thư viện \(gained().videos) video")
    }

    private static func seedPhotos() async {
        for s in Vault.all() { Vault.remove(s.id) }
        remember()
        guard let d = PipelineTest.photo(shift: 0) else { return }
        for _ in 0..<10 { _ = Vault.append(d, to: Shot(kind: .photo, flaws: PipelineTest.flaws)) }
        NSLog("SEEDED %d", Vault.all().count)
        Saver.shared.onEvent = { e in if case .saved = e { NSLog("ONE SAVED") } }
        Saver.shared.retryAll()
        await Saver.shared.finishAll()
    }

    private static func recoverPhotos() async {
        let left = Vault.all().count
        Saver.shared.retryAll()
        await Saver.shared.finishAll()
        let n = gained().photos
        log(left > 0 && Vault.all().isEmpty && (10...11).contains(n), "Tắt khi đang xử lý ảnh: còn dở \(left), sau khi mở lại thư viện có \(n)/10 ảnh")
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
        remember()
        Saver.shared.retryAll()
        await Saver.shared.finishAll()
        log(gained().photos == 3 && Vault.all().isEmpty, "Cho quyền lại: đã lưu \(gained().photos)/3 ảnh")
    }
}
