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
                .task {
                    // Máy build gọi app với cờ này để kiểm tra tự động
                    if ProcessInfo.processInfo.arguments.contains("--self-test") {
                        let lines = await Task.detached { Diagnostics.run() }.value + (await PipelineTest.run())
                        for l in lines { NSLog("SELFTEST %@ %@", l.ok ? "OK" : "FAIL", l.text) }
                        NSLog("SELFTEST DONE")
                    }
                    if await SelfTest.runIfAsked() { return }
                    if ProcessInfo.processInfo.arguments.contains("--demo-photo") { camera.demo(.photo); return }
                    if ProcessInfo.processInfo.arguments.contains("--demo-video") { camera.demo(.video); return }
                    await camera.boot()
                }
        }
        .onChange(of: phase) { _, now in
            if now == .active { camera.resume() }
            if now == .background { camera.pause() }
        }
    }
}
