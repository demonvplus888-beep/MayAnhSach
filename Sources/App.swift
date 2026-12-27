import SwiftUI

@main
struct MayAnhSachApp: App {
    @StateObject private var camera = CameraModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(camera)
                .preferredColorScheme(.dark)
                .statusBarHidden()
                .task { await camera.boot() }
        }
        .onChange(of: phase) { _, now in
            if now == .active { camera.resume() }
            if now == .background { camera.pause() }
        }
    }
}
