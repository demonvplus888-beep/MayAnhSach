import AVFoundation

enum FormatPicker {
    /// Định dạng 16:9 đúng độ phân giải và tốc độ. HDR cần khung hình 10 bit với không gian màu HLG.
    static func pick(_ d: AVCaptureDevice, width: Int, fps: Int, hdr: Bool) -> AVCaptureDevice.Format? {
        let match = d.formats.filter { f in
            let size = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            guard Int(size.width) == width, Int(size.height) == width * 9 / 16 else { return false }
            let kind = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            if hdr {
                guard kind == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                      f.supportedColorSpaces.contains(.HLG_BT2020) else { return false }
            } else {
                guard kind == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                        || kind == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else { return false }
            }
            return f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(fps) && $0.minFrameRate <= Double(fps) }
        }
        // Cùng góc nhìn thì chọn loại lấy được đủ điểm ảnh của cảm biến khi zoom, để 3× nét hơn
        func rank(_ f: AVCaptureDevice.Format) -> (Float, Int) { (f.videoFieldOfView, f.secondaryNativeResolutionZoomFactors.count) }
        return match.max { rank($0) < rank($1) }
    }
}
