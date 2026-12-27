import AVFoundation
import AVKit
import SwiftUI

/// Hiện khung hình ngang của cảm biến, xoay 90° thành dọc.
struct PreviewView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    let mirrored: Bool
    let onButton: () -> Void

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.backgroundColor = .black
        v.clipsToBounds = true
        v.video = layer
        layer.videoGravity = .resizeAspectFill
        v.layer.addSublayer(layer)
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
        v.setNeedsLayout()
    }

    final class Host: UIView {
        var video: AVSampleBufferDisplayLayer?
        var mirrored = false

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let video else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video.setAffineTransform(.identity)
            video.bounds = CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width)
            video.position = CGPoint(x: bounds.midX, y: bounds.midY)
            let turn = CGAffineTransform(rotationAngle: .pi / 2)
            video.setAffineTransform(mirrored ? turn.concatenating(CGAffineTransform(scaleX: -1, y: 1)) : turn)
            CATransaction.commit()
        }
    }
}
