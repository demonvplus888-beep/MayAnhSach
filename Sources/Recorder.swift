import AVFoundation
import VideoToolbox

/// Ghi video từ các khung hình đã được xoá chấm. `slow` là số lần kéo chậm.
final class Recorder {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private var audio: AVAssetWriterInput?
    private var origin: CMTime?
    private let slow: Int32
    let url: URL

    init(width: Int, height: Int, angle: CGFloat, fps: Int, slow: Int, hdr: Bool, prores: Bool) throws {
        self.slow = Int32(slow)
        url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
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
        if slow == 1 {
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
        guard writer.status == .writing else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        if origin == nil {
            origin = time
            writer.startSession(atSourceTime: time)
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
        guard origin != nil, writer.status == .writing, let audio, audio.isReadyForMoreMediaData else { return }
        audio.append(buffer)
    }

    func finish(_ done: @escaping (Bool) -> Void) {
        guard origin != nil, writer.status == .writing else {
            writer.cancelWriting()
            done(false)
            return
        }
        video.markAsFinished()
        audio?.markAsFinished()
        writer.finishWriting { done(self.writer.status == .completed) }
    }
}
