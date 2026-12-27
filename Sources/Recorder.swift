import AVFoundation
import VideoToolbox

/// Ghi video từ các khung hình đã được xoá chấm. `slow` là số lần kéo chậm.
final class Recorder {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private var audio: AVAssetWriterInput?
    private var origin: CMTime?
    private var early: [CMSampleBuffer] = []   // tiếng tới trước khung hình đầu tiên
    private let slow: Int32
    private var broken = false
    let url: URL
    /// Gọi một lần nếu đang ghi mà gặp lỗi, ví dụ hết dung lượng
    var onFailure: (() -> Void)?

    init(url: URL, width: Int, height: Int, angle: CGFloat, fps: Int, slow: Int, hdr: Bool, prores: Bool, sound: Bool) throws {
        self.slow = Int32(slow)
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // Ghi thành từng đoạn ngắn: app bị tắt đột ngột thì phần đã ghi vẫn mở được
        writer.movieFragmentInterval = CMTime(value: 1, timescale: 1)
        writer.initialMovieFragmentInterval = CMTime(value: 1, timescale: 2)
        var settings: [String: Any] = [
            AVVideoCodecKey: prores ? AVVideoCodecType.proRes422 : AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        if !prores {
            // Khoảng 27 Mb/s cho 4K 30, 55 Mb/s cho 4K 60
            var extra: [String: Any] = [
                AVVideoAverageBitRateKey: Int(Double(width * height) * Double(fps / slow) * 0.11),
                AVVideoExpectedSourceFrameRateKey: fps / slow
            ]
            if hdr { extra[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
            settings[AVVideoCompressionPropertiesKey] = extra
        }
        if hdr {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
            ]
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw CocoaError(.fileWriteUnknown) }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = true
        video.transform = CGAffineTransform(rotationAngle: angle * .pi / 180)
        if writer.canAdd(video) { writer.add(video) }
        if slow == 1, sound {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 160_000
            ])
            a.expectsMediaDataInRealTime = true
            if writer.canAdd(a) { writer.add(a); audio = a }
        }
        if !writer.startWriting() { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    func appendVideo(_ buffer: CMSampleBuffer) {
        guard writer.status == .writing else {
            if !broken { broken = true; onFailure?() }
            return
        }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        if origin == nil {
            origin = time
            writer.startSession(atSourceTime: time)
            let kept = early.filter { CMTimeCompare(CMSampleBufferGetPresentationTimeStamp($0), time) >= 0 }
            early = []
            kept.forEach(appendAudio)
        }
        guard video.isReadyForMoreMediaData, let origin else { return }
        if slow == 1 { video.append(buffer); return }
        let moved = CMTimeAdd(origin, CMTimeMultiply(CMTimeSubtract(time, origin), multiplier: slow))
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: moved, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: buffer,
                                              sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy)
        if let copy { video.append(copy) }
    }

    func appendAudio(_ buffer: CMSampleBuffer) {
        guard writer.status == .writing, let audio else { return }
        if origin == nil {
            // Hình qua chống rung nên tới sau tiếng: giữ lại để không mất tiếng đoạn đầu
            if early.count < 100 { early.append(buffer) }
            return
        }
        guard audio.isReadyForMoreMediaData else { return }
        audio.append(buffer)
    }

    /// done(false) chỉ khi chưa ghi được khung hình nào
    func finish(_ done: @escaping (Bool) -> Void) {
        // Lỗi giữa chừng thì không huỷ file: các đoạn đã ghi vẫn dùng được
        guard origin != nil else { writer.cancelWriting(); done(false); return }
        guard writer.status == .writing else { done(true); return }
        video.markAsFinished()
        audio?.markAsFinished()
        writer.finishWriting { _ = self.writer; done(true) }
    }
}
