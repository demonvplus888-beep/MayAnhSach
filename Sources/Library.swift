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
        perform({
            let options = PHAssetResourceCreationOptions()
            // Gần đầy bộ nhớ thì chuyển hẳn file sang Ảnh thay vì chép thêm một bản
            let size = ((try? video.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) / 1_000_000
            options.shouldMoveFile = Vault.freeMB() < size + 500
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: video, options: options)
        }, done)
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
}
