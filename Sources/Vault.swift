import Foundation

/// Chỉnh sau khi chụp: nâng vùng tối, tăng nét, bộ lọc màu, xoá bóng đèn
struct Look: Codable, Equatable {
    var lift = 0.0
    var sharpen = 0.0
    // Để trống được, vì file của bản cũ không có các mục này
    var style: Style?
    var amount: Double?
    var ghost: Bool?
    var filter: Style { (amount ?? 1) > 0.01 ? style ?? .none : .none }
    /// Không đổi màu, không đổi nét
    var isEmpty: Bool { lift < 0.02 && sharpen < 0.02 && filter == .none }
}

/// Một lần chụp hoặc quay đang chờ lưu
struct Shot: Codable, Identifiable {
    enum Kind: String, Codable { case photo, night, video }
    var id = UUID().uuidString
    var kind: Kind
    var created = Date()
    var files: [String] = []
    var live: String?
    var flaws = Flaws()
    var zoom = 1.0
    var look = Look()
    var blur: Double?
    var attempts = 0
    var saved = false
}

/// Kho trên máy, nằm trong app Tệp. File gốc được ghi vào đây trước mọi bước xử lý
/// và chỉ bị xoá khi thư viện Ảnh báo đã lưu xong.
enum Vault {
    static let root: URL = {
        var u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Chua luu", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
        return u
    }()

    static func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    static func url(_ shot: Shot, _ name: String) -> URL { folder(shot.id).appendingPathComponent(name) }

    @discardableResult
    static func write(_ shot: Shot) -> Bool {
        do {
            try FileManager.default.createDirectory(at: folder(shot.id), withIntermediateDirectories: true)
            try JSONEncoder().encode(shot).write(to: url(shot, "info.json"), options: .atomic)
            return true
        } catch { return false }
    }

    /// Thêm một tấm vào lần chụp. Trả về nil nếu máy không ghi được, ví dụ hết dung lượng.
    static func append(_ data: Data, to shot: Shot) -> Shot? {
        var s = shot
        let name = "goc-\(s.files.count).heic"
        guard write(s), (try? data.write(to: url(s, name), options: .atomic)) != nil else { return nil }
        s.files.append(name)
        return write(s) ? s : nil
    }

    static func load(_ id: String) -> Shot? {
        if let d = try? Data(contentsOf: folder(id).appendingPathComponent("info.json")), let s = try? JSONDecoder().decode(Shot.self, from: d) { return s }
        // Mất file thông tin nhưng còn hình thì vẫn cứu
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder(id).path)) ?? []).sorted()
        if names.contains("video.mov") { return Shot(id: id, kind: .video, files: ["video.mov"]) }
        let photos = names.filter { $0.hasPrefix("goc-") }
        return photos.isEmpty ? nil : Shot(id: id, kind: .photo, files: [photos[0]])
    }

    static func all() -> [Shot] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.compactMap(load).sorted { $0.created < $1.created }
    }

    /// Chuyển file không mở được sang chỗ khác, không xoá
    static func setAside(_ shot: Shot) -> Bool {
        let to = root.deletingLastPathComponent().appendingPathComponent("Khong mo duoc", isDirectory: true)
        try? FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        return (try? FileManager.default.moveItem(at: folder(shot.id), to: to.appendingPathComponent(shot.id))) != nil
    }

    static func size(_ shot: Shot) -> Int {
        shot.files.reduce(0) { $0 + (((try? FileManager.default.attributesOfItem(atPath: url(shot, $1).path))?[.size] as? Int) ?? 0) }
    }

    static func remove(_ id: String) { try? FileManager.default.removeItem(at: folder(id)) }

    /// Dung lượng còn trống, tính bằng MB
    static func freeMB() -> Int {
        #if canImport(Darwin)
        let v = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let bytes = v?.volumeAvailableCapacityForImportantUsage ?? 0
        return Int((bytes > 0 ? bytes : Int64(v?.volumeAvailableCapacity ?? 0)) / 1_000_000)
        #else
        return 100_000
        #endif
    }
}

/// Mức dung lượng an toàn
enum Space {
    static func canStart(video: Bool, prores: Bool, freeMB: Int) -> Bool { freeMB > (video ? (prores ? 8000 : 1200) : 250) }
    static func mustStop(prores: Bool, freeMB: Int) -> Bool { freeMB < (prores ? 2500 : 600) }
}
