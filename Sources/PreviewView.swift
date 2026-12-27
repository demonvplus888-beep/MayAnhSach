import AVFoundation
import AVKit
import SwiftUI

/// Hiện khung hình ngang của cảm biến, xoay 90° thành dọc.
struct PreviewView: UIViewRepresentable {
    let finder: AVCaptureVideoPreviewLayer
    let layer: AVSampleBufferDisplayLayer
    let native: Bool
    let mirrored: Bool
    let onButton: () -> Void

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.backgroundColor = .black
        v.clipsToBounds = true
        v.video = layer
        layer.videoGravity = .resizeAspectFill
        v.layer.addSublayer(layer)
        v.finder = finder
        v.layer.addSublayer(finder)
        // Nút âm lượng và nút Điều khiển camera cũng chụp được
        if #available(iOS 17.2, *) {
            let press = onButton
            v.addInteraction(AVCaptureEventInteraction { event in
                if event.phase == .ended { press() }
            })
        }
        return v
    }

    func updateUIView(_ v: Host, context: Context) {
        v.mirrored = mirrored
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        finder.isHidden = !native
        CATransaction.commit()
        v.setNeedsLayout()
    }

    final class Host: UIView {
        var video: CALayer?
        var finder: AVCaptureVideoPreviewLayer?
        var mirrored = false

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let video else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            finder?.frame = bounds
            video.setAffineTransform(.identity)
            video.bounds = CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width)
            video.position = CGPoint(x: bounds.midX, y: bounds.midY)
            let turn = CGAffineTransform(rotationAngle: .pi / 2)
            video.setAffineTransform(mirrored ? turn.concatenating(CGAffineTransform(scaleX: -1, y: 1)) : turn)
            CATransaction.commit()
        }
    }
}

/// Bản mờ của khung hình phủ kín phía sau, để màn hình không còn mảng đen.
struct Backdrop: UIViewRepresentable {
    let layer: CALayer
    let mirrored: Bool

    func makeUIView(context: Context) -> PreviewView.Host {
        let v = PreviewView.Host()
        v.backgroundColor = .black
        v.clipsToBounds = true
        v.isUserInteractionEnabled = false
        v.video = layer
        layer.contentsGravity = .resizeAspectFill
        v.layer.addSublayer(layer)
        return v
    }

    func updateUIView(_ v: PreviewView.Host, context: Context) {
        v.mirrored = mirrored
        v.setNeedsLayout()
    }
}
