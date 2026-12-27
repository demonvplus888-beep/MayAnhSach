import AVFoundation
import UIKit

/// Xử lý và lưu lần lượt từng lần chụp trong kho. App bị tắt giữa chừng thì lần mở sau làm tiếp.
final class Saver {
    static let shared = Saver()

    enum Event {
        case saved(UIImage?, note: String)
        case kept(Library.Problem)
        case pending(Int)
    }
    var onEvent: ((Event) -> Void)?

    private let lock = NSLock()
    private var waiting: Set<String> = []
    private var tail: Task<Void, Never>?
    private var open: Set<String> = []   // đang chụp hoặc đang quay, chưa được đụng vào

    func add(_ id: String) {
        lock.withLock {
            open.remove(id)
            guard !waiting.contains(id) else { return }
            waiting.insert(id)
            let before = tail
            tail = Task.detached(priority: .userInitiated) { [self] in
                await before?.value
                let token = await Saver.holdBackground()
                await run(id)
                await Saver.releaseBackground(token)
                lock.withLock { _ = waiting.remove(id) }
                emit(.pending(Vault.all().count))
            }
        }
        emit(.pending(Vault.all().count))
    }

    /// Làm lại mọi file chưa lưu, trừ lần quay đang diễn ra
    func retryAll() {
        let busy = lock.withLock { open }
        for s in Vault.all() where !busy.contains(s.id) { add(s.id) }
    }

    func hold(_ id: String) { lock.withLock { _ = open.insert(id) } }
    func drop(_ id: String) {
        lock.withLock { _ = open.remove(id) }
        Vault.remove(id)
    }

    func finishAll() async {
        while let t = lock.withLock({ waiting.isEmpty ? nil : tail }) { await t.value }
    }

    private func emit(_ e: Event) { DispatchQueue.main.async { self.onEvent?(e) } }

    /// Xin hệ thống thêm thời gian khi người dùng thoát app lúc đang lưu
    @MainActor static func holdBackground(_ name: String = "save") -> UIBackgroundTaskIdentifier {
        var id = UIBackgroundTaskIdentifier.invalid
        id = UIApplication.shared.beginBackgroundTask(withName: name) {
            UIApplication.shared.endBackgroundTask(id)
        }
        return id
    }

    @MainActor static func releaseBackground(_ id: UIBackgroundTaskIdentifier) {
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }

    private func run(_ id: String) async {
        guard var shot = Vault.load(id) else { return }
        if shot.saved { Vault.remove(id); return }
        shot.attempts += 1
        Vault.write(shot)
        let problem: Library.Problem?
        var small: UIImage?
        var note = ""
        switch shot.kind {
        case .video:
            let url = Vault.url(shot, shot.files.first ?? "video.mov")
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if size == 0 { Vault.remove(id); return }   // bị tắt trước khi có khung hình nào
            guard let info = await Saver.movieInfo(url) else {
                if shot.attempts >= 3, Vault.setAside(shot) {
                    emit(.kept(Library.Problem(text: "Có một video không mở được, đã chuyển sang thư mục Khong mo duoc trong app Tệp.", denied: false)))
                    return
                }
                // Chưa mở được thì vẫn giữ nguyên file, không xoá
                emit(.kept(Library.Problem(text: "Có một video chưa mở được. File gốc vẫn được giữ trong app Tệp.", denied: false)))
                return
            }
            small = info.image
            problem = await Saver.wait { Library.save(video: url, done: $0) }
        case .photo, .night:
            let made = await Saver.develop(shot)
            guard let data = made.data else {
                emit(.kept(Library.Problem(text: "Chưa đọc được ảnh gốc, file vẫn được giữ.", denied: false)))
                return
            }
            small = PhotoFixer.thumbnail(data)
            note = made.note
            var first = await Saver.wait { Library.save(photo: data, movie: made.movie, done: $0) }
            if let e = first, !e.denied, made.movie != nil {
                first = await Saver.wait { Library.save(photo: data, movie: nil, done: $0) }
                note = "Đã lưu ảnh, phần Live bị lỗi."
            }
            problem = first
        }
        if let problem {
            if problem.denied { shot.attempts -= 1 }
            Vault.write(shot)
            emit(.kept(problem))
            return
        }
        // Đánh dấu trước khi xoá, để nếu bị tắt đúng lúc này thì không lưu trùng
        shot.saved = true
        Vault.write(shot)
        Vault.remove(id)
        emit(.saved(small, note: note))
    }

    /// Tạo ảnh hoàn chỉnh. Đã hỏng 2 lần thì lưu thẳng ảnh gốc, để một tấm lỗi không làm kẹt cả kho.
    private static func develop(_ shot: Shot) async -> (data: Data?, movie: URL?, note: String) {
        let raw: [Data] = shot.files.compactMap { try? Data(contentsOf: Vault.url(shot, $0)) }
        guard let first = raw.first else { return (nil, nil, "") }
        let movie = shot.live.map { Vault.url(shot, $0) }
        if shot.attempts > 2 { return (first, movie, "Đã lưu ảnh gốc, chưa xử lý được.") }
        if shot.kind == .night {
            if let d = autoreleasepool(invoking: { PhotoFixer.night(raw, flaws: shot.flaws, zoom: shot.zoom, look: shot.look) }) { return (d, nil, "") }
            return (first, nil, "Chưa ghép được ảnh đêm, đã lưu một tấm.")
        }
        var note = ""
        var fixed: Data?
        if let blur = shot.blur {
            fixed = autoreleasepool { PhotoFixer.portrait(first, flaws: shot.flaws, zoom: shot.zoom, strength: blur, look: shot.look) }
            if fixed == nil { note = "Không tách được chủ thể, đã lưu ảnh thường." }
        }
        if fixed == nil { fixed = autoreleasepool { PhotoFixer.fix(first, flaws: shot.flaws, zoom: shot.zoom, look: shot.look) } }
        if fixed == nil { note = "Đã lưu ảnh gốc, chưa xử lý được." }
        guard let movie else { return (fixed ?? first, nil, note) }
        if shot.flaws.isEmpty, shot.look.filter == .none { return (fixed ?? first, movie, note) }
        let clean = await LiveFixer.fixInTime(movie, flaws: shot.flaws, zoom: shot.zoom, look: shot.look)
        return (fixed ?? first, clean ?? movie, note)
    }

    /// Thời lượng và ảnh đại diện; nil nếu file không mở được
    static func movieInfo(_ url: URL) async -> (seconds: Double, image: UIImage?)? {
        let asset = AVURLAsset(url: url)
        guard let playable = try? await asset.load(.isPlayable), playable,
              let length = try? await asset.load(.duration), CMTimeGetSeconds(length) > 0.1 else { return nil }
        let maker = AVAssetImageGenerator(asset: asset)
        maker.appliesPreferredTrackTransform = true
        maker.maximumSize = CGSize(width: 200, height: 200)
        let image = await withCheckedContinuation { (c: CheckedContinuation<UIImage?, Never>) in
            maker.generateCGImageAsynchronously(for: .zero) { image, _, _ in
                _ = maker
                c.resume(returning: image.map { UIImage(cgImage: $0) })
            }
        }
        return (CMTimeGetSeconds(length), image)
    }

    static func wait(_ f: @escaping (@escaping (Library.Problem?) -> Void) -> Void) async -> Library.Problem? {
        await withCheckedContinuation { c in f { c.resume(returning: $0) } }
    }
}
