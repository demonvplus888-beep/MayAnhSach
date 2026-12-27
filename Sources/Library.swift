import Foundation
import Photos

/// Lưu vào thư viện Ảnh và báo đúng lý do khi không lưu được.
enum Library {
    struct Problem {
        let text: String
        let denied: Bool
    }

    static func save(photo: Data, movie: URL?, done: @escaping (Problem?) -> Void) {
        perform({
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: photo, options: nil)
            if let movie { request.addResource(with: .pairedVideo, fileURL: movie, options: nil) }
        }, done)
    }

    static func save(video: URL, done: @escaping (Problem?) -> Void) {
        perform({ PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: video, options: nil) }, done)
    }

    private static func perform(_ change: @escaping () -> Void, _ done: @escaping (Problem?) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                done(Problem(text: "App chưa có quyền lưu vào Ảnh.", denied: true))
                return
            }
            PHPhotoLibrary.shared().performChanges(change) { ok, error in
                if ok { done(nil); return }
                let e = error as NSError?
                done(Problem(text: "Ảnh từ chối lưu, mã \(e?.domain ?? "?") \(e?.code ?? 0).", denied: false))
            }
        }
    }

    private static func target(_ ext: String) -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(f.string(from: Date()) + "." + ext)
    }

    static func backup(_ data: Data, name ext: String) -> Bool { (try? data.write(to: target(ext))) != nil }
    static func backup(_ url: URL) -> Bool { (try? FileManager.default.copyItem(at: url, to: target("mov"))) != nil }
}
