import SwiftUI

/// Bố cục phủ kín màn hình: hình tràn hai mép, nút nằm đè lên trên.
struct ContentView: View {
    @EnvironmentObject var cam: CameraModel

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                Color.black
                if cam.denied {
                    DeniedView().frame(width: geo.size.width, height: geo.size.height)
                } else {
                    Backdrop(layer: cam.glow, mirrored: cam.isFront)
                        .frame(width: geo.size.width, height: geo.size.height)
                    Color.black.opacity(0.45)
                    Finder()
                        .frame(width: geo.size.width, height: finderHeight(geo.size))
                        .offset(y: finderTop(geo.size))
                        .animation(.easeInOut(duration: 0.25), value: cam.mode.isVideo)
                    controls(geo.size)
                }
            }
        }
        .ignoresSafeArea()
        .tint(.yellow)
        .alert("Chưa lưu được vào Ảnh", isPresented: Binding(get: { cam.problem != nil }, set: { if !$0 { cam.problem = nil } })) {
            if cam.needsPermission {
                Button("Mở Cài đặt") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(cam.problem ?? "")
        }
    }

    private func finderHeight(_ s: CGSize) -> CGFloat {
        cam.mode.isVideo ? min(s.height, s.width * 16 / 9) : s.width * 4 / 3
    }

    private func finderTop(_ s: CGSize) -> CGFloat {
        let room = s.height - finderHeight(s)
        return cam.mode.isVideo ? room * 0.4 : room * 0.43
    }

    private func controls(_ s: CGSize) -> some View {
        VStack(spacing: 0) {
            TopBar().padding(.top, s.height * 0.072)
            Spacer()
            if !cam.message.isEmpty {
                Text(cam.message)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(.bottom, 8)
                    .onTapGesture { cam.message = "" }
            }
            if cam.mode == .portrait, !cam.editing {
                HStack {
                    Text("Độ mờ nền").font(.footnote)
                    Slider(value: $cam.blurStrength, in: 0.3...2)
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 6)
            }
            if cam.picking, cam.mode != .slow, !cam.editing { StyleBar().padding(.bottom, 10).transition(.opacity) }
            if cam.editing { SpotTools() } else { ZoomBar(dial: cam.dial) }
            ShutterButton().padding(.top, 18)
            BottomBar().padding(.top, 14)
        }
        .padding(.bottom, s.height * 0.035)
        .frame(width: s.width, height: s.height)
    }
}

struct DeniedView: View {
    var body: some View {
        VStack(spacing: 16) {
            Text("Chưa có quyền dùng camera").font(.title3.bold())
            Button("Mở Cài đặt") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.black)
        }
    }
}

struct IconButton: View {
    let icon: String
    let label: String
    var on = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(on ? Color.yellow : Color.white)
                .frame(width: 44, height: 44)
                .background(Color.black.opacity(0.35), in: Circle())
        }
        .accessibilityLabel(label)
    }
}

struct TopBar: View {
    @EnvironmentObject var cam: CameraModel
    @State private var settings = false

    private var flashIcon: String {
        switch cam.flash {
        case .on: return "bolt.fill"
        case .off: return "bolt.slash.fill"
        default: return "bolt.badge.automatic.fill"
        }
    }

    var body: some View {
        HStack {
            if !cam.mode.isVideo {
                IconButton(icon: flashIcon, label: "Đèn flash", on: cam.flash == .on) {
                    cam.flash = cam.flash == .auto ? .on : (cam.flash == .on ? .off : .auto)
                }
            }
            if cam.mode == .photo {
                IconButton(icon: cam.live ? "livephoto" : "livephoto.slash", label: "Live Photo", on: cam.live) {
                    cam.live.toggle()
                    cam.reload()
                }
                IconButton(icon: cam.night ? "moon.fill" : "moon", label: "Chụp đêm", on: cam.night) { cam.night.toggle(); cam.reload() }
            }
            if cam.mode.isVideo, !cam.isRecording { FormatButtons() }
            Spacer()
            if cam.isRecording {
                Text(String(format: "%02d:%02d", cam.seconds / 60, cam.seconds % 60))
                    .font(.headline.monospacedDigit())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.red, in: Capsule())
            }
            Spacer()
            if !cam.mode.isVideo {
                Button {
                    cam.timer = cam.timer == 0 ? 3 : (cam.timer == 3 ? 10 : 0)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "timer")
                        if cam.timer > 0 { Text("\(cam.timer)s") }
                    }
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(cam.timer > 0 ? Color.yellow : Color.white)
                    .frame(minWidth: 44, minHeight: 44)
                    .padding(.horizontal, cam.timer > 0 ? 8 : 0)
                    .background(Color.black.opacity(0.35), in: Capsule())
                }
                .accessibilityLabel("Hẹn giờ")
            }
            if cam.isTele {
                IconButton(icon: "bandage", label: "Chỉnh chấm", on: cam.editing) {
                    cam.editing.toggle()
                    cam.showOriginal = false
                }
            }
            if cam.mode != .slow, !cam.editing {
                IconButton(icon: "camera.filters", label: "Bộ lọc màu", on: cam.style != .none) {
                    withAnimation(.easeOut(duration: 0.2)) { cam.picking.toggle() }
                }
            }
            if !cam.isRecording {
                IconButton(icon: "gearshape", label: "Cài đặt", on: cam.pending > 0) { settings = true }
            }
        }
        .padding(.horizontal, 16)
        .sheet(isPresented: $settings) { SettingsView().environmentObject(cam) }
    }
}

struct FormatButtons: View {
    @EnvironmentObject var cam: CameraModel

    var body: some View {
        if cam.mode == .video {
            pill(cam.fourK ? "4K" : "HD") { cam.fourK.toggle(); cam.reload() }
            pill("\(cam.fps)") {
                cam.fps = cam.fps == 24 ? 30 : (cam.fps == 30 && !cam.prores ? 60 : 24)
                cam.reload()
            }
            pill("HDR", on: cam.hdr) { cam.hdr.toggle(); cam.reload() }
            pill("ProRes", on: cam.prores) {
                cam.prores.toggle()
                if cam.prores, cam.fps == 60 { cam.fps = 30 }
                if cam.prores { cam.message = "ProRes rất nặng, 4K khoảng 6 GB mỗi phút." }
                cam.reload()
            }
        } else {
            pill("\(cam.slowFps) fps") { cam.slowFps = cam.slowFps == 120 ? 240 : 120; cam.reload() }
        }
    }

    private func pill(_ text: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(on ? Color.yellow : Color.white)
                .fixedSize()
                .frame(minWidth: 40, minHeight: 44)
                .padding(.horizontal, 6)
                .background(Color.black.opacity(0.35), in: Capsule())
        }
    }
}

struct Finder: View {
    @EnvironmentObject var cam: CameraModel
    @State private var pinchStart: Double?
    @State private var focusPoint: CGPoint?
    @State private var bias: Float = 0
    @State private var hideFocus: Task<Void, Never>?
    @State private var touched: Date?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                PreviewView(finder: cam.finder, layer: cam.display, native: cam.native, mirrored: cam.isFront, onButton: { cam.shutter() })
                // Che lúc camera đổi định dạng bằng chính hình cuối đã làm mờ, để mắt không thấy hình đứng hay nhảy cỡ
                if let c = cam.cover {
                    Image(uiImage: c)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                if cam.grid { GridLines().stroke(Color.white.opacity(0.35), lineWidth: 0.7) }
                if cam.grid, !cam.editing { LevelView() }
                if cam.editing { marks(geo.size) }
                if let p = focusPoint, !cam.editing { focusBox.position(p) }
                if cam.countdown > 0 {
                    Text("\(cam.countdown)").font(.system(size: 110, weight: .semibold)).shadow(radius: 8)
                }
                if cam.locked {
                    Text("ĐÃ KHOÁ NÉT VÀ SÁNG")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.yellow, in: Capsule())
                        .position(x: geo.size.width / 2, y: 80)
                }
                Color.black.opacity(cam.blink ? 1 : 0)
            }
            .contentShape(Rectangle())
            .gesture(drag(geo.size))
            .simultaneousGesture(pinch)
        }
        .clipped()
    }

    private var focusBox: some View {
        HStack(spacing: 6) {
            Rectangle().stroke(Color.yellow, lineWidth: 1.5).frame(width: 74, height: 74)
            Image(systemName: "sun.max.fill")
                .foregroundStyle(.yellow)
                .offset(y: CGFloat(-bias) * 16)
        }
    }

    private func marks(_ size: CGSize) -> some View {
        ForEach(cam.spots) { s in
            mark(s, in: size)
        }
        .allowsHitTesting(false)
    }

    /// Cảm biến (x, y) sang màn hình dọc: (-y, x)
    private func mark(_ s: Spot, in size: CGSize) -> some View {
        let long: Double = Double(size.height) * cam.digitalZoom
        let side: CGFloat = CGFloat(max(30.0, s.r * long * 2.6))
        let x: CGFloat = size.width / 2 - CGFloat(s.y * long)
        let y: CGFloat = size.height / 2 + CGFloat(s.x * long)
        let chosen: Bool = cam.spots.indices.contains(cam.selected) && cam.spots[cam.selected].id == s.id
        let color: Color = chosen ? .orange : .white
        return Circle()
            .stroke(color, lineWidth: 2)
            .frame(width: side, height: side)
            .position(x: x, y: y)
    }

    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                if touched == nil { touched = Date() }
                if !cam.editing, focusPoint != nil, abs(g.translation.height) > 12 {
                    bias = Float(max(-3, min(3, -g.translation.height / 60)))
                    cam.setBias(bias)
                }
            }
            .onEnded { g in
                let held = Date().timeIntervalSince(touched ?? Date())
                touched = nil
                let dx = g.translation.width, dy = g.translation.height
                if pinchStart == nil, !cam.editing, !cam.isRecording, abs(dx) > 70, abs(dx) > abs(dy) * 2 {
                    step(dx < 0 ? 1 : -1)   // vuốt ngang để đổi chế độ
                    return
                }
                guard pinchStart == nil, hypot(g.translation.width, g.translation.height) < 10 else { return }
                tap(g.location, size, hold: held > 0.5)
            }
    }

    private func step(_ by: Int) {
        let all = Mode.allCases
        guard let i = all.firstIndex(of: cam.mode), all.indices.contains(i + by) else { return }
        cam.setMode(all[i + by])
    }

    private func tap(_ p: CGPoint, _ size: CGSize, hold: Bool) {
        if cam.editing {
            let ux = (p.x - size.width / 2) / size.height
            let uy = (p.y - size.height / 2) / size.height
            cam.tapSpot(x: Double(uy), y: Double(-ux))
            return
        }
        focusPoint = p
        bias = 0
        let across = Double(p.x / size.width)
        let x = Double(p.y / size.height), y = cam.isFront ? across : 1 - across
        hideFocus?.cancel()
        if hold { cam.lockFocus(x: x, y: y); return }
        cam.focus(x: x, y: y)
        hideFocus = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { focusPoint = nil }
        }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { g in
                if pinchStart == nil { pinchStart = cam.zoom }
                cam.setZoom((pinchStart ?? 1) * Double(g.magnification))
            }
            .onEnded { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { pinchStart = nil }
            }
    }
}

struct GridLines: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        for i in 1...2 {
            let x = r.width * CGFloat(i) / 3, y = r.height * CGFloat(i) / 3
            p.move(to: CGPoint(x: x, y: 0))
            p.addLine(to: CGPoint(x: x, y: r.height))
            p.move(to: CGPoint(x: 0, y: y))
            p.addLine(to: CGPoint(x: r.width, y: y))
        }
        return p
    }
}

struct ZoomBar: View {
    @EnvironmentObject var cam: CameraModel
    @ObservedObject var dial: Dial

    private func text(_ v: Double) -> String {
        let s = v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
        return s.replacingOccurrences(of: ".", with: ",")
    }

    var body: some View {
        let list = cam.isFront ? [1.0] : cam.stops
        let active = list.last { $0 <= dial.value + 0.001 }
        HStack(spacing: 8) {
            ForEach(list, id: \.self) { s in
                let on = s == active
                Button { cam.setZoom(s, smooth: true) } label: {
                    Text(on ? text((dial.value * 10).rounded() / 10) + "×" : text(s))
                        .font(.system(size: on ? 14 : 13, weight: .semibold))
                        .foregroundStyle(on ? Color.yellow : Color.white)
                        .frame(width: 44, height: 44)
                        .background(Color.black.opacity(on ? 0.6 : 0.35), in: Circle())
                }
                .accessibilityLabel("Zoom " + text(s))
            }
            if cam.mode == .photo, !cam.isFront, dial.value >= 1, dial.value < (cam.stops.last ?? 3) {
                Button { cam.full48.toggle(); cam.reload() } label: {
                    Text("48MP")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(cam.full48 ? Color.yellow : Color.white)
                        .frame(width: 60, height: 44)
                        .background(Color.black.opacity(cam.full48 ? 0.6 : 0.35), in: Capsule())
                }
                .accessibilityLabel("Ảnh 48 megapixel")
            }
        }
    }
}

/// Dải bộ lọc màu, xem trước ngay trên khung ngắm
struct StyleBar: View {
    @EnvironmentObject var cam: CameraModel

    var body: some View {
        VStack(spacing: 8) {
            if cam.style != .none {
                HStack {
                    Text("Đậm nhạt").font(.footnote)
                    Slider(value: $cam.styleAmount, in: 0.1...1).accessibilityLabel("Độ đậm bộ lọc")
                }
                .padding(.horizontal, 28)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Style.allCases, id: \.self) { item($0) }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func item(_ s: Style) -> some View {
        Button { cam.style = s } label: {
            Text(s.title)
                .font(.system(size: 13, weight: .semibold))
                .fixedSize()
                .foregroundStyle(cam.style == s ? Color.black : Color.white)
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .background(cam.style == s ? Color.yellow : Color.black.opacity(0.45), in: Capsule())
        }
    }
}

struct SpotTools: View {
    @EnvironmentObject var cam: CameraModel

    private var size: Binding<Double> {
        Binding(get: { cam.spots.indices.contains(cam.selected) ? cam.spots[cam.selected].r : 0.011 },
                set: { cam.resizeSpot($0) })
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Chạm vào chấm để thêm").font(.footnote).foregroundStyle(.secondary)
                Spacer()
            }
            HStack(spacing: 12) {
                Button(cam.showOriginal ? "Xem đã xoá" : "Xem gốc") { cam.showOriginal.toggle() }
                Slider(value: size, in: 0.003...0.04).accessibilityLabel("Cỡ vùng xoá")
                Button("Bỏ chấm", role: .destructive) { cam.removeSpot() }
            }
            .disabled(cam.spots.isEmpty)
            .font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, 16)
    }
}

struct ModeBar: View {
    @EnvironmentObject var cam: CameraModel

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Mode.allCases, id: \.self) { item($0) }
        }
        .padding(3)
        .background(Color.black.opacity(0.35), in: Capsule())
        .opacity(cam.isRecording ? 0 : 1)
        .animation(.easeOut(duration: 0.18), value: cam.mode)
        .sensoryFeedback(.selection, trigger: cam.mode)
    }

    private func item(_ m: Mode) -> some View {
        Button { cam.setMode(m) } label: {
            Text(m.title)
                .font(.system(size: 12, weight: .semibold))
                .fixedSize()
                .foregroundStyle(cam.mode == m ? Color.yellow : Color.white)
                .padding(.horizontal, 9)
                .frame(minHeight: 40)
                .background(Color.white.opacity(cam.mode == m ? 0.2 : 0), in: Capsule())
        }
    }
}

struct ShutterButton: View {
    @EnvironmentObject var cam: CameraModel

    var body: some View {
        Button { cam.shutter() } label: { face }
            .disabled(!cam.isReady || (cam.isBusy && !cam.isRecording))
            .accessibilityLabel(!cam.mode.isVideo ? "Chụp" : (cam.isRecording ? "Dừng quay" : "Quay"))
    }

    private var face: some View {
        ZStack {
            Circle().stroke(Color.white, lineWidth: 4).frame(width: 76, height: 76)
            RoundedRectangle(cornerRadius: cam.isRecording ? 8 : 32)
                .fill(cam.mode.isVideo ? Color.red : Color.white)
                .frame(width: cam.isRecording ? 32 : 64, height: cam.isRecording ? 32 : 64)
                .opacity(cam.isBusy ? 0.4 : 1)
            if cam.isBusy { ProgressView() }
        }
        .animation(.easeOut(duration: 0.2), value: cam.isRecording)
    }
}

struct BottomBar: View {
    @EnvironmentObject var cam: CameraModel

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) }
            } label: {
                ZStack {
                    Color.black.opacity(0.35)
                    if let t = cam.thumb { Image(uiImage: t).resizable().scaledToFill() }
                }
                .frame(width: 48, height: 48)
                .clipShape(Circle())
                .overlay(alignment: .topTrailing) {
                    if cam.pending > 0 {
                        Text("\(cam.pending)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.black)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(Color.yellow, in: Capsule())
                    }
                }
            }
            .accessibilityLabel("Mở Ảnh")
            Spacer()
            ModeBar()
            Spacer()
            IconButton(icon: "arrow.triangle.2.circlepath", label: "Đổi camera") { cam.flip() }
                .disabled(cam.isRecording)
        }
        .padding(.horizontal, 16)
    }
}
