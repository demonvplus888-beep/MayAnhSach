import CoreMotion
import SwiftUI

/// Thước cân ngang giữa khung ngắm, chỉ hiện khi máy gần thẳng.
struct LevelView: View {
    @StateObject private var level = LevelModel()

    var body: some View {
        ZStack {
            if let tilt = level.tilt {
                Capsule()
                    .fill(abs(tilt) < 0.7 ? Color.yellow : Color.white)
                    .frame(width: 110, height: 2)
                    .rotationEffect(.degrees(level.base - tilt))
            }
        }
        .allowsHitTesting(false)
        .onAppear { level.start() }
        .onDisappear { level.stop() }
    }
}

final class LevelModel: ObservableObject {
    @Published var tilt: Double?
    @Published var base = 0.0
    private let motion = CMMotionManager()

    func start() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1 / 30
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let g = data?.gravity else { return }
            let flat = hypot(g.x, g.y) < 0.5
            let angle = atan2(g.x, -g.y) * 180 / .pi
            let near = (angle / 90).rounded() * 90
            let off = angle - near
            let next: Double? = flat || abs(off) > 10 ? nil : (off * 5).rounded() / 5
            if self.base != -near { self.base = -near }
            if self.tilt != next { self.tilt = next }   // chỉ vẽ lại khi góc thật sự đổi
        }
    }

    func stop() { motion.stopDeviceMotionUpdates() }
}
