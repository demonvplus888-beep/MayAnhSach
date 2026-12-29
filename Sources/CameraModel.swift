import AVFoundation
import Photos
import SwiftUI

enum Mode: String, CaseIterable {
    case slow, video, photo, portrait
    var isVideo: Bool { self == .slow || self == .video }
    var title: String {
        switch self {
        case .slow: return "CHẬM"
        case .video: return "VIDEO"
        case .photo: return "ẢNH"
        case .portrait: return "CHÂN DUNG"
        }
    }
}

struct Lens: Identifiable, Equatable {
    let id: String
    let device: AVCaptureDevice
    let base: Double
}

enum Setting {
    static func bool(_ k: String, _ d: Bool) -> Bool { UserDefaults.standard.object(forKey: "set." + k) as? Bool ?? d }
    static func int(_ k: String, _ d: Int) -> Int { UserDefaults.standard.object(forKey: "set." + k) as? Int ?? d }
    static func set(_ k: String, _ v: Any) { UserDefaults.standard.set(v, forKey: "set." + k) }
}

/// Số zoom để riêng: kéo zoom chỉ vẽ lại thanh zoom, không vẽ lại cả màn hình
final class Dial: ObservableObject {
    @Published var value = 1.0
}

final class CameraModel: NSObject, ObservableObject {
    let dial = Dial()
    @Published var mode: Mode = .photo
    var zoom: Double = 1 { didSet { if zoom != oldValue { dial.value = zoom } } }
    @Published var switching = false   // đang đổi ống kính hoặc định dạng, che bằng lớp mờ
    @Published var style: Style = .none { didSet { syncStyle() } }
    @Published var styleAmount = 1.0 { didSet { syncStyle() } }
    @Published var picking = false     // đang mở dải bộ lọc
    @Published var fixGhost = Setting.bool("fixGhost", true) { didSet { Setting.set("fixGhost", fixGhost) } }
    @Published var stops: [Double] = [1]
    @Published var isFront = false
    @Published var flash: AVCaptureDevice.FlashMode = .auto
    @Published var timer = 0
    @Published var live = Setting.bool("live", true) { didSet { Setting.set("live", live) } }
    @Published var full48 = false   // chỉ cho cảnh đang chụp: zoom dưới 1x hay đổi chế độ thì tự tắt
    @Published var hdr = Setting.bool("hdr", true) { didSet { Setting.set("hdr", hdr) } }
    @Published var prores = false
    @Published var night = false
    @Published var blurStrength = 1.0
    @Published var fourK = Setting.bool("fourK", true) { didSet { Setting.set("fourK", fourK) } }
    @Published var fps = Setting.int("fps", 30) { didSet { Setting.set("fps", fps) } }
    @Published var slowFps = 120
    @Published var countdown = 0
    @Published var grid = Setting.bool("grid", true) { didSet { Setting.set("grid", grid) } }
    @Published var editing = false
    @Published var showOriginal = false { didSet { sync() } }
    @Published var spots: [Spot] = []
    @Published var selected = 0
    @Published var isRecording = false
    @Published var seconds = 0
    @Published var isBusy = false
    @Published var isReady = false
    @Published var denied = false
    @Published var message = ""
    @Published var problem: String?
    @Published var needsPermission = false
    @Published var thumb: UIImage?
    @Published var pending = 0
    @Published var locked = false
    @Published var guardLight = Setting.bool("guardLight", true) { didSet { Setting.set("guardLight", guardLight); syncGuard() } }
    @Published var useTele = Setting.bool("useTele", false) { didSet { Setting.set("useTele", useTele); rebuildLenses() } }
    @Published var blink = false

    /// Khung ngắm lấy thẳng từ hệ thống, không trễ. Dùng khi không phải vẽ bộ lọc hay vá vết.
    let finder = AVCaptureVideoPreviewLayer()
    @Published var native = false
    /// Khung ngắm tự vẽ, chỉ hiện khi có bộ lọc hoặc dùng cam tele
    let display = AVSampleBufferDisplayLayer()
    let glow = CALayer()                // nền mờ phủ kín màn hình
    @Published var cover: UIImage?      // hình cuối đã làm mờ, che lúc camera đổi định dạng

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "camera.session", qos: .userInitiated)
    private let frameQueue = DispatchQueue(label: "camera.frames", qos: .userInteractive)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()

    // Chỉ dùng trên sessionQueue
    private var input: AVCaptureDeviceInput?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var jobs: [Int64: PhotoJob] = [:]
    private var usesHDR = false

    /// Những gì đang thật sự được cài trên camera. Giống hệt thì đổi chế độ không phải đụng tới camera.
    private struct Setup: Equatable {
        var lens = "", kind = "", width = 0, fps = 0
        var hdr = false, full = false, live = false, hold = false
    }
    private var applied: Setup?      // chỉ dùng trên luồng chính
    private var smallPhoto: CMVideoDimensions?
    // Chỉ dùng trên sessionQueue: định dạng ảnh hệ thống đã chọn cho từng ống, để lần sau cài thẳng một lần
    private var photoFormats: [String: AVCaptureDevice.Format] = [:]
    private var directPhoto = true
    private var liveInOne = true     // bật được Live ngay trong lần cài đầu

    // Dùng chung giữa các luồng, bảo vệ bằng khoá
    private struct Shared {
        var spots: [Spot] = []
        var halo: Halo?
        var zoom = 1.0
        var raw = false
        var probe: CGPoint?
        var probeHalf = 0.0
        var refine = false
        var skip = 0
        var showEvery = 1
        var guardOn = false
        var guardBias: Float = 0
        var userBias: Float = 0
        var hush = false          // chưa hiện hình, đợi zoom đúng
        var quiet = 0             // số khung bỏ qua sau khi zoom xong
        var style = Style.none
        var amount = 1.0
        var native = false
        var reveal = false        // khung đầu tiên được hiện lại
        var nextZoom: Double?     // zoom mới nhất đang chờ, gộp các lần kéo liên tiếp
    }
    private let lock = NSLock()
    private var shared = Shared()

    // Chỉ dùng trên frameQueue
    private var recorder: Recorder?
    private var frameSize = (w: 0, h: 0)
    private var frameCount = 0
    private var dropped = 0
    private let memory = HealMemory()
    private var exposure = ExposureGuard()
    private let styler = StyleRenderer()
    private var lastBack = 0.0
    private var latest: CVPixelBuffer?
    private var coreHits = 0

    private var backLenses: [Lens] = []
    private var allLenses: [Lens] = []
    private var filming: String?   // lần quay đang diễn ra trong kho
    private var ticks = 0
    private var frontLens: Lens?
    private var lens: Lens?
    private var clock: Timer?
    private var countTask: Task<Void, Never>?
    private var configured = false
    /// Cụm góc rộng + chính ghép thành một ống ảo: zoom 0,5× tới 9× không phải tắt camera. Không có cam tele trong cụm này.
    private var combo: Lens?
    private var comboChecks: [String: Bool] = [:]
    private var inFlight = 0             // ảnh đã bấm nhưng hệ thống chưa giao xong
    private var later: (() -> Void)?     // việc chờ ảnh xong mới làm

    // MARK: Khởi động

    @MainActor
    func boot() async {
        guard !configured else { return }
        guard await AVCaptureDevice.requestAccess(for: .video) else { denied = true; return }
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        findLenses()
        guard let first = backLenses.first(where: { $0.base == 1 }) ?? backLenses.first ?? frontLens else {
            message = "Không tìm thấy camera."
            return
        }
        configured = true
        watch()
        Saver.shared.onEvent = { [weak self] e in self?.handle(e) }
        Saver.shared.retryAll()   // làm tiếp những file còn dở từ lần trước
        finder.session = session
        finder.videoGravity = .resizeAspectFill
        sessionQueue.async { self.setUpOutputs() }
        select(lens(for: first.base) ?? first, zoom: first.base)
    }

    /// Cuộc gọi, app khác giành camera, hoặc lỗi hệ thống
    private func watch() {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] note in
            guard let self else { return }
            if self.isRecording { self.toggleRecording() }
            // Thoát ra màn hình chính hay khoá app thì không phải lỗi, không cần báo
            let why = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
            if why == AVCaptureSession.InterruptionReason.videoDeviceNotAvailableInBackground.rawValue { return }
            self.message = "Camera đang bị ứng dụng khác dùng."
        }
        _ = center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { [weak self] _ in
            self?.message = ""
        }
        _ = center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.isRecording { self.toggleRecording() }
            self.resume()
        }
        _ = center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            switch ProcessInfo.processInfo.thermalState {
            case .critical:
                if self.isRecording { self.toggleRecording() }
                self.message = "Máy quá nóng, đã dừng và lưu video."
            case .serious: self.message = "Máy đang nóng. Nên chuyển 4K 30 hoặc HD."
            default: break
            }
        }
    }

    private func handle(_ e: Saver.Event) {
        switch e {
        case .saved(let image, let note):
            if let image { thumb = image }
            if !note.isEmpty { message = note }
        case .kept(let p):
            problem = p.text + " Ảnh và video vẫn được giữ trong máy, app sẽ tự lưu lại khi mở lần sau."
            needsPermission = p.denied
        case .pending(let n): pending = n
        }
    }

    func retrySaving() { Saver.shared.retryAll() }

    /// Máy giả lập không có camera: chiếu khung hình giả để xem bố cục
    func demo(_ m: Mode, style s: Style = .none) {
        mode = m
        style = s
        picking = s != .none
        stops = [0.5, 1, 2, 3]
        zoom = 3
        isReady = true
        message = ""
        if let b = PipelineTest.demoFrame(wide: m.isVideo) {
            frameCount = 0
            show(styler.apply(b, style: s, amount: 1))
            native = false
        }
    }

    func resume() {
        guard configured else { return }
        retrySaving()
        sessionQueue.async { if !self.session.isRunning { self.session.startRunning() } }
    }

    func pause() {
        if isRecording { toggleRecording() }
        sessionQueue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    private func findLenses() {
        func device(_ type: AVCaptureDevice.DeviceType, _ side: AVCaptureDevice.Position) -> AVCaptureDevice? {
            AVCaptureDevice.default(type, for: .video, position: side)
        }
        var list: [Lens] = []
        if let d = device(.builtInUltraWideCamera, .back) { list.append(Lens(id: "ultra", device: d, base: 0.5)) }
        if let d = device(.builtInWideAngleCamera, .back) { list.append(Lens(id: "wide", device: d, base: 1)) }
        if let d = device(.builtInTelephotoCamera, .back) {
            var factor = 3.0
            if let triple = device(.builtInTripleCamera, .back) {
                let f = triple.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
                if let a = f.first, let b = f.last, f.count > 1, a > 0 { factor = b / a }
            } else if let dual = device(.builtInDualCamera, .back),
                      let f = dual.virtualDeviceSwitchOverVideoZoomFactors.first {
                factor = f.doubleValue
            }
            list.append(Lens(id: "tele", device: d, base: factor))
        }
        allLenses = list
        if let d = device(.builtInDualWideCamera, .back), d.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue == 2 {
            combo = Lens(id: "combo", device: d, base: 0.5)
        }
        if let d = device(.builtInWideAngleCamera, .front) { frontLens = Lens(id: "front", device: d, base: 1) }
        pickLenses()
    }

    /// Mặc định bỏ cam tele: nút 3× phóng từ cam chính nên không đi qua cảm biến hỏng
    private func pickLenses() {
        let hasWide = allLenses.contains { $0.id == "wide" }
        backLenses = allLenses.filter { $0.id != "tele" || useTele || !hasWide }
        var s = Set(allLenses.map { $0.base })
        if hasWide { s.insert(2) }
        stops = s.sorted()
    }

    private func rebuildLenses() {
        guard configured, !isRecording else { return }
        pickLenses()
        editing = false
        if !isFront, let l = lens(for: zoom) { select(l, zoom: zoom) }
    }

    /// Ống kính hợp với mức zoom và chế độ hiện tại
    private func lens(for total: Double) -> Lens? {
        if isFront { return frontLens }
        // 48MP chỉ có ở cam chính. Giữ nó khi zoom xuống góc rộng sẽ bắt camera tắt bật liên tục
        if full48, mode != .photo || total < 0.999 {
            full48 = false
            message = "Đã tắt 48MP để zoom và đổi chế độ mượt."
        }
        let real = backLenses.last { $0.base <= total + 0.001 } ?? backLenses.first
        if real?.id == "tele" { return real }
        return comboFits() ? combo : real
    }

    /// Chỉ dùng ống ảo khi nó cho đủ chất lượng như ống thật
    private func comboFits() -> Bool { comboFault() == nil }

    /// Lý do chưa dùng được ống ảo, nil là dùng được
    private func comboFault() -> String? {
        guard let combo, let wide = allLenses.first(where: { $0.id == "wide" }) else { return "máy không có" }
        if !mode.isVideo {
            if night { return "đang bật chụp đêm" }   // phơi sáng tay cần ống thật
            if full48, !combo.device.formats.contains(where: { $0.supportedMaxPhotoDimensions.contains { $0.width >= 8000 } }) { return "đang bật 48MP" }
        }
        let width = mode == .video && fourK ? 3840 : 1920, rate = mode == .slow ? slowFps : fps, bright = mode == .video && hdr
        let key = mode.isVideo ? "\(width) \(rate) \(bright)" : "photo"
        if let known = comboChecks[key] { return known ? nil : "ống ghép kém nét hơn" }
        func sharp(_ f: AVCaptureDevice.Format?) -> Bool { !(f?.secondaryNativeResolutionZoomFactors.isEmpty ?? true) }
        func still(_ d: AVCaptureDevice) -> Bool { d.formats.contains { $0.isHighestPhotoQualitySupported && sharp($0) } }
        var fits: Bool
        if mode.isVideo {
            let a = FormatPicker.pick(combo.device, width: width, fps: rate, hdr: bright), b = FormatPicker.pick(wide.device, width: width, fps: rate, hdr: bright)
            fits = a != nil && (sharp(a) || !sharp(b))
        } else {
            fits = still(combo.device) || !still(wide.device)
        }
        comboChecks[key] = fits
        return fits ? nil : "ống ghép kém nét hơn"
    }

    /// Mức zoom so với cam chính, để tính vị trí bóng đèn. Ống có vết thì dùng zoom của chính ống đó.
    var seamless: String { comboFault().map { "Không: " + $0 } ?? "Có" }
    /// Thời gian của những lần đổi camera gần đây, để tìm bước chậm
    private(set) var journal: [String] = []

    private var shotZoom: Double { flaws.isEmpty ? max(1, zoom) : lock.withLock { shared.zoom } }

    private func syncFinder() {
        let on = !isTele && (style == .none || mode == .slow)
        if native != on { native = on }
        lock.withLock { shared.native = on }
    }

    /// Đang giao ảnh thì đợi xong mới đụng tới camera, để không mất tấm nào
    private func whenIdle(_ work: @escaping () -> Void) {
        if inFlight == 0 { work(); return }
        later = work
        message = "Đang nhận ảnh…"
        // Hệ thống không trả lời thì cũng không để nút bị kẹt
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            guard self.later != nil else { return }
            self.inFlight = min(1, self.inFlight)
            self.landed()
        }
    }

    private func landed() {
        DispatchQueue.main.async {
            self.inFlight = max(0, self.inFlight - 1)
            guard self.inFlight == 0, let work = self.later else { return }
            self.later = nil
            self.message = ""
            work()
        }
    }

    private var switchStart = 0.0
    private func endSwitch() {
        if switching, let last = journal.last, !last.contains("tổng") {
            journal[journal.count - 1] = last + String(format: ", tổng %.2f giây", CFAbsoluteTimeGetCurrent() - switchStart)
        }
        switching = false
        withAnimation(.easeOut(duration: 0.22)) { cover = nil }
    }

    /// Ống kính đang dùng có vết cần chỉnh không
    var isTele: Bool { lens?.id == "tele" }

    private func setUpOutputs() {
        session.beginConfiguration()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: frameQueue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .quality
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let mic = AVCaptureDevice.default(for: .audio),
           let micInput = try? AVCaptureDeviceInput(device: mic), session.canAddInput(micInput) {
            session.addInput(micInput)
            audioOutput.setSampleBufferDelegate(self, queue: frameQueue)
            if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
        }
        session.commitConfiguration()
    }

    // MARK: Ống kính, zoom

    /// Zoom số trên ống kính hiện tại
    var digitalZoom: Double { max(1, zoom / (lens?.base ?? 1)) }

    private var key: String { spotKey(mode == .portrait ? .photo : mode) }
    private func spotKey(_ m: Mode) -> String { "spots2." + (lens?.id ?? "") + "." + m.rawValue }
    private func savedSpots(_ k: String) -> [Spot]? {
        UserDefaults.standard.data(forKey: k).flatMap { try? JSONDecoder().decode([Spot].self, from: $0) }
    }

    private func select(_ next: Lens, zoom total: Double) {
        lens = next
        zoom = total
        if selected != 0 { selected = 0 }
        var refine = false
        if next.id == "tele", let saved = savedSpots(key) {
            spots = saved
        } else if next.id == "tele" {
            // Vị trí chấm đo từ ảnh màn hình, sẽ được chỉnh lại theo hình thật
            let k = mode.isVideo ? 0.96 : 1.0   // khung video rộng hơn khung ảnh một chút
            spots = [Spot(x: -0.073 * k, y: -0.219 * k, r: 0.0075)]
            refine = true
        } else {
            spots = []
        }
        var halo: Halo?
        if next.id == "tele" {
            halo = (mode.isVideo ? Halo(x: -0.0763, y: -0.2023) : Halo(x: -0.079, y: -0.2115))
        }
        let digital = max(1, total / next.base)
        let current = mode
        let rate = mode == .slow ? slowFps : fps
        let clean = spots.isEmpty && halo == nil   // chống rung điện tử làm chấm chạy, chỉ bật khi ống kính sạch
        var plan = Setup(lens: next.id)
        if current.isVideo {
            plan.kind = current.rawValue
            plan.width = mode == .video && fourK ? 3840 : 1920
            plan.fps = rate
            plan.hdr = mode == .video && hdr
            plan.hold = current == .video && clean
        } else {
            // Ảnh và Chân dung dùng chung một cách cài
            plan.kind = "photo"
            plan.full = full48 && (next.id == "wide" || next.id == "combo")
            plan.live = live && !plan.full
        }
        let want = plan
        syncFinder()
        lock.withLock {
            shared.spots = spots
            shared.halo = halo
            shared.refine = refine
            shared.showEvery = current == .slow ? max(1, rate / 30) : 1
            shared.style = current == .slow ? .none : style
        }
        if want == applied {
            slide(to: digital)
            return
        }
        let same = applied?.lens == want.lens
        let from = applied.map { "\($0.kind) \($0.lens)" } ?? "mở app"
        applied = want
        let t0 = CFAbsoluteTimeGetCurrent()
        switchStart = t0
        switching = true
        isReady = false
        locked = false
        lock.withLock {
            shared.guardBias = 0
            shared.userBias = 0
            shared.guardOn = guardLight
            shared.zoom = digital
            shared.skip = 12
            shared.hush = true
            shared.nextZoom = nil
        }
        frameQueue.async {
            self.exposure.reset()
            self.coreHits = 0
        }
        // Phòng khi camera không gửi khung hình nào
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if self.applied == want { self.endSwitch() } }
        let turned = isFront
        frameQueue.async {
            guard let p = self.latest, let small = StyleRenderer.tiny(p) else { return }
            let image = UIImage(cgImage: small, scale: 1, orientation: turned ? .leftMirrored : .right)
            DispatchQueue.main.async { if self.switching { withAnimation(.easeOut(duration: 0.1)) { self.cover = image } } }
        }
        sessionQueue.async {
            let t1 = CFAbsoluteTimeGetCurrent()
            self.session.beginConfiguration()
            // Vẫn ống kính cũ thì không tháo ra lắp lại
            if !same || self.input?.device != next.device {
                if let old = self.input { self.session.removeInput(old); self.input = nil }
                if let new = try? AVCaptureDeviceInput(device: next.device), self.session.canAddInput(new) {
                    self.session.addInput(new)
                    self.input = new
                }
            }
            var formatOK = true, exact = true, direct = false, stage = 0.0
            if current.isVideo {
                if !self.videoOutput.automaticallyConfiguresOutputBufferDimensions {
                    self.videoOutput.deliversPreviewSizedOutputBuffers = false
                    self.videoOutput.automaticallyConfiguresOutputBufferDimensions = true
                }
                self.session.sessionPreset = .inputPriority
                self.session.automaticallyConfiguresCaptureDeviceForWideColor = false
                formatOK = self.setFormat(next.device, width: want.width, fps: rate, hdr: want.hdr, zoom: digital)
                if formatOK {
                    self.usesHDR = want.hdr
                } else {
                    exact = false
                    self.usesHDR = false
                    formatOK = self.setFormat(next.device, width: 1920, fps: current == .slow ? 120 : 30, hdr: false, zoom: digital)
                    DispatchQueue.main.async { self.message = "Ống kính này không hỗ trợ mức đã chọn, đang dùng HD." }
                }
            } else if let known = self.photoFormats[next.id], self.directPhoto, !want.live, self.setPhoto(next.device, known, want, zoom: digital) {
                direct = true
                self.usesHDR = false
            } else if self.session.canSetSessionPreset(.photo) {
                self.videoOutput.automaticallyConfiguresOutputBufferDimensions = true
                self.session.automaticallyConfiguresCaptureDeviceForWideColor = true
                self.session.sessionPreset = .photo
                self.usesHDR = false
            }
            // Kiểu ảnh phải áp dụng xong mới biết kích thước; video thì đã biết hết nên gộp một lần cho nhanh
            var fast = false
            if !current.isVideo, !direct {
                // Làm hết những gì làm được ngay trong lần đầu: mỗi lần áp dụng là camera khựng thêm nửa giây
                self.dress(want, next.device)
                if want.live, self.liveInOne, self.photoFormats[next.id] != nil, !self.photoOutput.isLivePhotoCaptureEnabled {
                    fast = MASAttempt { self.photoOutput.isLivePhotoCaptureEnabled = true } == nil
                    if !fast { self.liveInOne = false }
                }
                self.session.commitConfiguration()
                stage = CFAbsoluteTimeGetCurrent() - t1
                self.photoFormats[next.id] = next.device.activeFormat
                self.applyZoom(digital)
                self.session.beginConfiguration()
                self.setPhotoSize(next.device, full: want.full)
            }
            self.dress(want, next.device)
            let movie = want.live && self.photoOutput.isLivePhotoCaptureSupported
            if !current.isVideo || !movie, self.photoOutput.isLivePhotoCaptureEnabled != movie { self.photoOutput.isLivePhotoCaptureEnabled = movie }
            self.session.commitConfiguration()
            if direct, want.live, !self.photoOutput.isLivePhotoCaptureEnabled {
                // Cài thẳng mà mất Live Photo thì từ nay quay lại cách cũ
                self.directPhoto = false
                self.session.beginConfiguration()
                self.videoOutput.automaticallyConfiguresOutputBufferDimensions = true
                self.session.automaticallyConfiguresCaptureDeviceForWideColor = true
                self.session.sessionPreset = .photo
                self.session.commitConfiguration()
                self.session.beginConfiguration()
                self.setPhotoSize(next.device, full: want.full)
                if self.photoOutput.isLivePhotoCaptureSupported { self.photoOutput.isLivePhotoCaptureEnabled = true }
                self.session.commitConfiguration()
            }
            let t2 = CFAbsoluteTimeGetCurrent()
            if !current.isVideo { self.quickenPreview(next.device) }
            // Bỏ khoá nét, khoá sáng còn lại từ lần trước
            if (try? next.device.lockForConfiguration()) != nil {
                if next.device.isFocusModeSupported(.continuousAutoFocus) { next.device.focusMode = .continuousAutoFocus }
                if next.device.isExposureModeSupported(.continuousAutoExposure) { next.device.exposureMode = .continuousAutoExposure }
                next.device.setExposureTargetBias(0, completionHandler: nil)
                // Chỉ đổi ống theo mức zoom, không tự nhảy sang góc rộng khi lại gần
                if next.id == "combo", !next.device.fallbackPrimaryConstituentDevices.isEmpty { next.device.fallbackPrimaryConstituentDevices = [] }
                next.device.unlockForConfiguration()
            }
            if !same || self.rotation == nil {
                self.rotation = AVCaptureDevice.RotationCoordinator(device: next.device, previewLayer: nil)
            }
            self.applyZoom(digital)
            if !self.session.isRunning { self.session.startRunning() }
            let t3 = CFAbsoluteTimeGetCurrent()
            let line = String(format: "\(from) sang \(want.kind) \(want.lens)\(want.full ? " 48MP" : "")\(direct ? " (thẳng)" : "")\(want.live ? " Live" : "")\(fast ? " (gộp)" : ""): chờ %.2f, đổi %.2f (lần đầu %.2f), chỉnh %.2f", t1 - t0, t2 - t1, stage, t3 - t2)
            DispatchQueue.main.async { self.journal = Array((self.journal + [line]).suffix(12)) }
            self.lock.withLock {
                self.shared.hush = false
                self.shared.quiet = current.isVideo ? 1 : 2
            }
            let ok = self.input != nil && formatOK, precise = exact
            DispatchQueue.main.async {
                self.isReady = ok
                if !ok || !precise { self.applied = nil }
                if !ok { self.endSwitch(); self.message = "Không bật được ống kính này." }
            }
        }
    }

    /// Định dạng khung hình, hướng và chống rung. Chỉ đụng tới mục nào khác hiện tại. Chạy trên sessionQueue
    private func dress(_ want: Setup, _ d: AVCaptureDevice) {
        let format = self.usesHDR ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let using = (self.videoOutput.videoSettings?[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value
        if using != format, self.videoOutput.availableVideoPixelFormatTypes.contains(format) {
            self.videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]
        }
        if let c = self.videoOutput.connection(with: .video) {
            if c.isVideoRotationAngleSupported(0), c.videoRotationAngle != 0 { c.videoRotationAngle = 0 }
            // Kiểu cinematic giữ hình lại rất lâu mới trả ra, làm lệch tiếng và trễ mọi thao tác
            let steady: AVCaptureVideoStabilizationMode = want.hold ? .standard : .off
            if c.isVideoStabilizationSupported, c.preferredVideoStabilizationMode != steady { c.preferredVideoStabilizationMode = steady }
        }
        if let c = self.finder.connection {
            if c.isVideoRotationAngleSupported(90), c.videoRotationAngle != 90 { c.videoRotationAngle = 90 }
            let steady: AVCaptureVideoStabilizationMode = want.hold && d.activeFormat.isVideoStabilizationModeSupported(.previewOptimized) ? .previewOptimized : .off
            if c.isVideoStabilizationSupported, c.preferredVideoStabilizationMode != steady { c.preferredVideoStabilizationMode = steady }
        }
    }

    private func syncStyle() {
        let v = mode == .slow ? Style.none : style, a = styleAmount
        lock.withLock { shared.style = v; shared.amount = a }
        syncFinder()
    }

    /// Khung ngắm 60 hình/giây nếu định dạng ảnh của ống kính cho phép. Trời tối máy vẫn tự hạ xuống được. Chạy trên sessionQueue
    private func quickenPreview(_ d: AVCaptureDevice) {
        guard d.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.maxFrameRate >= 60 }),
              (try? d.lockForConfiguration()) != nil else { return }
        d.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
        d.unlockForConfiguration()
    }

    /// Cài kiểu ảnh trong một lần, không qua kiểu có sẵn của hệ thống. Hỏng thì trả về false để dùng cách cũ. Chạy trên sessionQueue
    private func setPhoto(_ d: AVCaptureDevice, _ f: AVCaptureDevice.Format, _ want: Setup, zoom: Double) -> Bool {
        guard (try? d.lockForConfiguration()) != nil else { return false }
        let fault = MASAttempt {
            self.session.sessionPreset = .inputPriority
            self.session.automaticallyConfiguresCaptureDeviceForWideColor = false
            d.activeFormat = f
            if f.supportedColorSpaces.contains(.P3_D65) { d.activeColorSpace = .P3_D65 }
            d.videoZoomFactor = min(max(CGFloat(zoom), d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
            // Khung hình cho phần xem trước chỉ cần cỡ màn hình
            self.videoOutput.automaticallyConfiguresOutputBufferDimensions = false
            self.videoOutput.deliversPreviewSizedOutputBuffers = true
            self.setPhotoSize(d, full: want.full)
        }
        d.unlockForConfiguration()
        if let fault {
            directPhoto = false
            DispatchQueue.main.async { self.journal.append("Không cài thẳng được: " + fault) }
        }
        return fault == nil
    }

    /// Chạy trên sessionQueue
    private func setFormat(_ d: AVCaptureDevice, width: Int, fps: Int, hdr: Bool, zoom: Double) -> Bool {
        guard let best = FormatPicker.pick(d, width: width, fps: fps, hdr: hdr),
              (try? d.lockForConfiguration()) != nil else { return false }
        d.activeFormat = best
        d.activeColorSpace = hdr ? .HLG_BT2020 : .sRGB
        let step = CMTime(value: 1, timescale: CMTimeScale(fps))
        d.activeVideoMinFrameDuration = step
        d.activeVideoMaxFrameDuration = step
        // Đặt zoom cùng lúc để khung hình đầu tiên đã đúng cỡ
        d.videoZoomFactor = min(max(CGFloat(zoom), d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
        d.unlockForConfiguration()
        return true
    }

    /// Ảnh lớn nhất ống kính cho phép: 48 MP ở cam chính, 12 MP ở các cam khác. Chạy trên sessionQueue
    private func setPhotoSize(_ d: AVCaptureDevice, full: Bool) {
        let sizes = d.activeFormat.supportedMaxPhotoDimensions.sorted { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
        guard let small = sizes.first(where: { $0.width >= 4000 }) ?? sizes.last, let large = sizes.last else { return }
        smallPhoto = small
        let size = full ? large : small
        if photoOutput.maxPhotoDimensions.width != size.width { photoOutput.maxPhotoDimensions = size }
    }

    /// Áp dụng lại khi đổi Live Photo, 4K hoặc tốc độ khung hình
    func reload() {
        guard !isRecording, !isBusy, lens != nil else { return }
        whenIdle { if let l = self.lens(for: self.zoom) { self.select(l, zoom: self.zoom) } }
    }

    /// Trượt êm tới mức zoom mới
    private func slide(to digital: Double) {
        let marked = lock.withLock { () -> Bool in
            shared.nextZoom = nil
            return !shared.spots.isEmpty || shared.halo != nil
        }
        sessionQueue.async {
            guard let d = self.input?.device, !marked else { self.applyZoom(digital); return }   // ống có vết thì phải đổi ngay để vá đúng chỗ
            let from = max(0.01, Double(d.videoZoomFactor)), to = min(max(digital, Double(d.minAvailableVideoZoomFactor)), Double(d.maxAvailableVideoZoomFactor))
            let steps = abs(log2(to / from))
            guard steps > 0.02, (try? d.lockForConfiguration()) != nil else { return }
            d.ramp(toVideoZoomFactor: CGFloat(to), withRate: Float(steps / 0.28))
            d.unlockForConfiguration()
            self.lock.withLock { self.shared.zoom = to }
        }
    }

    /// Chạy trên sessionQueue
    private func applyZoom(_ digital: Double) {
        guard let d = input?.device, (try? d.lockForConfiguration()) != nil else { return }
        let z = min(max(CGFloat(digital), d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
        if d.isRampingVideoZoom { d.cancelVideoZoomRamp() }
        d.videoZoomFactor = z
        d.unlockForConfiguration()
        lock.withLock { shared.zoom = Double(z) }
    }

    /// Kéo hai ngón: gộp các lần kéo, camera chỉ nhận giá trị mới nhất
    private func chase(_ digital: Double) {
        let idle = lock.withLock { () -> Bool in
            defer { shared.nextZoom = digital }
            return shared.nextZoom == nil
        }
        guard idle else { return }
        sessionQueue.async {
            let z = self.lock.withLock { () -> Double? in
                defer { self.shared.nextZoom = nil }
                return self.shared.nextZoom
            }
            if let z { self.applyZoom(z) }
        }
    }

    /// `smooth`: bấm nút zoom thì trượt êm; kéo tay thì theo ngay
    func setZoom(_ value: Double, smooth: Bool = false) {
        guard !isBusy || isRecording, let now = lens else { return }
        if isFront {
            let z = min(max(value, 1), 5)
            zoom = z
            if smooth { slide(to: z) } else { chase(z) }
            return
        }
        let low = backLenses.first?.base ?? 1
        let high = max(9, (backLenses.last?.base ?? 1) * 3)
        let total = min(max(value, low), high)
        var next = lens(for: total) ?? now
        if isRecording { next = now }   // không đổi ống kính khi đang quay
        if next.id != now.id {
            whenIdle { self.select(next, zoom: total) }
        } else {
            zoom = max(total, now.base)
            let digital = zoom / now.base
            if smooth { slide(to: digital) } else { chase(digital) }
        }
    }

    func flip() {
        guard !isRecording, !isBusy else { return }
        if isFront {
            whenIdle {
                self.isFront = false
                if let back = self.lens(for: 1) { self.select(back, zoom: 1) }
            }
        } else if let front = frontLens {
            whenIdle {
                self.isFront = true
                self.editing = false
                self.select(front, zoom: 1)
            }
        }
    }

    func setMode(_ m: Mode) {
        guard m != mode, !isRecording, !isBusy, lens != nil else { return }
        whenIdle {
            self.mode = m
            if let l = self.lens(for: self.zoom) { self.select(l, zoom: self.zoom) }
        }
    }

    func focus(x: Double, y: Double) {
        let point = CGPoint(x: x, y: y)
        sessionQueue.async {
            guard let d = self.input?.device, (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusPointOfInterestSupported, d.isFocusModeSupported(.continuousAutoFocus) {
                d.focusPointOfInterest = point
                d.focusMode = .continuousAutoFocus
            }
            if d.isExposurePointOfInterestSupported, d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposurePointOfInterest = point
                d.exposureMode = .continuousAutoExposure
            }
            d.unlockForConfiguration()
        }
        locked = false
        lock.withLock { shared.userBias = 0 }
        syncGuard()
        applyBias()
    }

    /// Chạm giữ: lấy nét và đo sáng một lần rồi giữ nguyên
    func lockFocus(x: Double, y: Double) {
        focus(x: x, y: y)
        locked = true
        syncGuard()
        sessionQueue.asyncAfter(deadline: .now() + 0.8) {
            guard let d = self.input?.device, (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusModeSupported(.locked) { d.focusMode = .locked }
            if d.isExposureModeSupported(.locked) { d.exposureMode = .locked }
            d.unlockForConfiguration()
        }
    }

    func setBias(_ v: Float) {
        lock.withLock { shared.userBias = v }
        syncGuard()
        applyBias()
    }

    /// Chỉ tự chỉnh sáng khi người dùng không tự kéo hay khoá sáng
    private func syncGuard() {
        let on = guardLight && !locked
        lock.withLock {
            shared.guardOn = on && shared.userBias == 0
            if !on { shared.guardBias = 0 }
        }
        if !on { applyBias() }
    }

    private func applyBias() {
        sessionQueue.async {
            let v = self.lock.withLock { self.shared.userBias + self.shared.guardBias }
            guard let d = self.input?.device, d.exposureMode == .continuousAutoExposure,
                  (try? d.lockForConfiguration()) != nil else { return }
            d.setExposureTargetBias(min(max(v, d.minExposureTargetBias), d.maxExposureTargetBias), completionHandler: nil)
            d.unlockForConfiguration()
        }
    }

    // MARK: Chấm

    private func sync() {
        lock.withLock {
            shared.spots = spots
            shared.raw = showOriginal
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(spots) { UserDefaults.standard.set(data, forKey: key) }
        sync()
    }

    /// Toạ độ trên khung ngang gốc của cảm biến, đã chia cho cạnh dài
    func tapSpot(x: Double, y: Double) {
        let z = lock.withLock { shared.zoom }
        let sx = x / z, sy = y / z
        if let hit = spots.firstIndex(where: { hypot($0.x - sx, $0.y - sy) < max($0.r, 0.02 / z) }) {
            selected = hit
            return
        }
        lock.withLock {
            shared.probe = CGPoint(x: sx, y: sy)
            shared.probeHalf = 0.025
        }
    }

    func removeSpot() {
        guard spots.indices.contains(selected) else { return }
        spots.remove(at: selected)
        selected = 0
        save()
    }

    func resizeSpot(_ r: Double) {
        guard spots.indices.contains(selected) else { return }
        spots[selected].r = r
        save()
    }

    // MARK: Chụp

    func shutter() {
        if mode.isVideo { toggleRecording(); return }
        if let running = countTask {
            running.cancel()
            countTask = nil
            countdown = 0
            return
        }
        guard isReady, !isBusy else { return }
        if timer == 0 { capture(); return }
        countTask = Task { @MainActor in
            for i in stride(from: timer, to: 0, by: -1) {
                countdown = i
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            countdown = 0
            countTask = nil
            capture()
        }
    }

    /// Ảnh 3× từ cam chính được tăng nét nhẹ; càng tối càng giảm, để không làm lộ nhiễu
    private func look(_ d: AVCaptureDevice) -> Look {
        let down = lock.withLock { shared.guardBias }
        let enlarged = !isFront && !isTele && zoom >= 2.4
        let iso = d.iso
        return Look(lift: Double(min(0.45, max(0, -down * 0.28))), sharpen: enlarged ? (iso < 400 ? 0.5 : (iso < 1200 ? 0.25 : 0)) : 0,
                    style: style == .none ? nil : style, amount: styleAmount, ghost: fixGhost)
    }

    private func capture() {
        guard isReady, !isBusy, inFlight < 3, later == nil else { return }
        guard Space.canStart(video: false, prores: false, freeMB: Vault.freeMB()) else {
            problem = "Máy sắp hết dung lượng. Hãy xoá bớt rồi chụp tiếp."
            return
        }
        isBusy = true
        if night, mode == .photo { captureNight(); return }
        let list = flaws, wanted = flash, blur = mode == .portrait ? blurStrength : nil
        let z = shotZoom
        let z48 = zoom >= 1.9   // từ 2x thì phần giữa cảm biến chỉ còn 12 MP, chụp 48 MP chỉ chậm thêm
        inFlight += 1
        sessionQueue.async {
            guard self.session.isRunning, let d = self.input?.device,
                  let c = self.photoOutput.connection(with: .video), c.isActive else {
                self.report("Camera chưa sẵn sàng.")
                self.landed()
                return
            }
            if let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture, c.isVideoRotationAngleSupported(angle) {
                c.videoRotationAngle = angle
            }
            let settings = self.makeSettings(.quality, small: blur != nil || z48)
            if self.photoOutput.isLivePhotoCaptureEnabled, blur == nil {
                settings.livePhotoMovieFileURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString + ".mov")
            }
            if self.photoOutput.supportedFlashModes.contains(wanted) { settings.flashMode = wanted }
            let id = settings.uniqueID
            var shot = Shot(kind: .photo, flaws: list, zoom: z, look: self.look(d), blur: blur)
            var stored = false
            Saver.shared.hold(shot.id)
            let job = PhotoJob(onShutter: { DispatchQueue.main.async { self.flashScreen() } }, onTaken: {
                // Cảm biến chụp xong là bấm tấm tiếp được, không đợi xử lý
                DispatchQueue.main.async { self.isBusy = false }
            }, onPhoto: { data in
                // Có ảnh là ghi xuống máy ngay, chưa xử lý gì
                if let s = Vault.append(data, to: shot) {
                    shot = s
                    stored = true
                } else {
                    self.saveDirect(data)
                }
            }, onDone: { got, movie in
                self.sessionQueue.async { self.jobs[id] = nil }
                if stored {
                    if let movie, (try? FileManager.default.moveItem(at: movie, to: Vault.url(shot, "live.mov"))) != nil {
                        shot.live = "live.mov"
                        Vault.write(shot)
                    }
                    Saver.shared.add(shot.id)
                } else if !got {
                    self.report("Chụp chưa được, thử lại.")
                }
                DispatchQueue.main.async { self.isBusy = false }
                self.landed()
            })
            self.jobs[id] = job
            self.photoOutput.capturePhoto(with: settings, delegate: job)
        }
    }

    /// Kho không ghi được thì đưa thẳng vào Ảnh
    private func saveDirect(_ data: Data) {
        Library.save(photo: data, movie: nil) { p in
            self.report(p == nil ? "Máy sắp đầy, đã lưu thẳng ảnh gốc." : "Máy hết dung lượng, không lưu được ảnh này.")
        }
    }

    private var flaws: Flaws { lock.withLock { Flaws(spots: shared.spots, halo: shared.halo) } }

    private func makeSettings(_ quality: AVCapturePhotoOutput.QualityPrioritization, small: Bool = false) -> AVCapturePhotoSettings {
        let settings: AVCapturePhotoSettings
        if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        } else {
            settings = AVCapturePhotoSettings()
        }
        settings.photoQualityPrioritization = quality
        settings.maxPhotoDimensions = small ? smallPhoto ?? photoOutput.maxPhotoDimensions : photoOutput.maxPhotoDimensions
        return settings
    }

    /// Phơi sáng lâu nhiều tấm rồi ghép lại
    private func captureNight() {
        let list = flaws
        let z = shotZoom
        let tone = Look(style: style == .none ? nil : style, amount: styleAmount, ghost: fixGhost)
        message = "Giữ yên máy…"
        sessionQueue.async {
            guard self.session.isRunning, let d = self.input?.device, d.isExposureModeSupported(.custom),
                  let c = self.photoOutput.connection(with: .video), c.isActive,
                  (try? d.lockForConfiguration()) != nil else { self.report("Ống kính này không chụp đêm được."); return }
            if let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture, c.isVideoRotationAngleSupported(angle) {
                c.videoRotationAngle = angle
            }
            let light = CMTimeGetSeconds(d.exposureDuration) * Double(d.iso) * 2
            let longest = min(0.2, CMTimeGetSeconds(d.activeFormat.maxExposureDuration))
            let iso = min(max(Float(light / longest), d.activeFormat.minISO), d.activeFormat.maxISO)
            let time = min(longest, max(light / Double(iso), CMTimeGetSeconds(d.activeFormat.minExposureDuration)))
            d.setExposureModeCustom(duration: CMTime(seconds: time, preferredTimescale: 1_000_000), iso: iso) { _ in
                self.sessionQueue.async { self.nightShot(Shot(kind: .night, flaws: list, zoom: z, look: tone), left: 8) }
            }
            d.unlockForConfiguration()
        }
    }

    /// Chạy trên sessionQueue. Từng tấm được ghi xuống máy ngay khi chụp xong.
    private func nightShot(_ shot: Shot, left: Int) {
        if left == 0 || !session.isRunning {
            if let d = input?.device, (try? d.lockForConfiguration()) != nil {
                d.exposureMode = .continuousAutoExposure
                d.unlockForConfiguration()
            }
            if shot.files.isEmpty { Saver.shared.drop(shot.id); report("Chụp đêm chưa được, thử lại."); return }
            report("Đang ghép ảnh, bạn có thể chụp tiếp.")
            Saver.shared.add(shot.id)
            return
        }
        Saver.shared.hold(shot.id)
        let settings = makeSettings(.speed)
        let id = settings.uniqueID
        var next = shot
        let job = PhotoJob(onShutter: {}, onTaken: {}, onPhoto: { data in
            if let s = Vault.append(data, to: next) { next = s }
        }, onDone: { _, movie in
            if let movie { try? FileManager.default.removeItem(at: movie) }
            self.sessionQueue.async {
                self.jobs[id] = nil
                self.nightShot(next, left: left - 1)
            }
        })
        jobs[id] = job
        photoOutput.capturePhoto(with: settings, delegate: job)
    }

    private func flashScreen() {
        blink = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { self.blink = false }
    }

    private func report(_ text: String) {
        DispatchQueue.main.async { self.isBusy = false; self.message = text }
    }

    // MARK: Quay

    func toggleRecording() { isRecording ? stopRecording() : startRecording() }

    private func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        isBusy = true
        DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = false }
        clock?.invalidate()
        clock = nil
        // Xin thêm thời gian để đóng file, phòng khi người dùng vừa thoát app
        let token = MainActor.assumeIsolated { Saver.holdBackground("video") }
        // Đi qua sessionQueue như lúc bắt đầu, để bấm dừng thật nhanh cũng không chạy trước lệnh quay
        sessionQueue.async { self.frameQueue.async {
            let lost = self.dropped
            let r = self.recorder
            self.recorder = nil
            let close = { (ok: Bool) in
                DispatchQueue.main.async {
                    if let id = self.filming {
                        self.filming = nil
                        if ok { Saver.shared.add(id) } else { Saver.shared.drop(id) }   // chưa có khung hình nào
                    }
                    self.isBusy = false
                    self.message = !ok ? "Đoạn quay quá ngắn." : (lost > 3 ? "Bị rớt \(lost) khung hình. Thử 30 fps hoặc tắt HDR." : "")
                    MainActor.assumeIsolated { Saver.releaseBackground(token) }
                }
            }
            guard let r else { close(false); return }
            r.finish(close)
        } }
    }

    private func startRecording() {
        guard isReady, !isBusy, inFlight == 0 else { return }
        let raw = prores && mode == .video
        guard Space.canStart(video: true, prores: raw, freeMB: Vault.freeMB()) else {
            problem = raw ? "ProRes cần trống ít nhất 8 GB. Hãy tắt ProRes hoặc xoá bớt." : "Cần trống ít nhất 1,2 GB để quay an toàn."
            return
        }
        let shot = Shot(kind: .video, files: ["video.mov"])
        Saver.shared.hold(shot.id)
        guard Vault.write(shot) else { problem = "Máy không ghi được file, chưa thể quay."; return }
        filming = shot.id
        isRecording = true
        seconds = 0
        ticks = 0
        let rate = mode == .slow ? slowFps : fps
        let slow = mode == .slow ? rate / 30 : 1
        DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = true }
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            self.seconds += 1
            self.ticks += 1
            if self.ticks % 3 == 0, Space.mustStop(prores: raw, freeMB: Vault.freeMB()) {
                self.stopRecording()
                self.problem = "Máy sắp hết dung lượng nên app đã dừng và lưu video."
            }
        }
        sessionQueue.async {
            let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture ?? 90
            let bright = self.usesHDR
            // Chỉ mở đường tiếng khi micro thật sự đang chạy
            let sound = self.audioOutput.connection(with: .audio)?.isActive ?? false
            self.frameQueue.async {
                let size = self.frameSize
                self.dropped = 0
                self.recorder = size.w > 0 ? try? Recorder(url: Vault.url(shot, "video.mov"), width: size.w, height: size.h, angle: angle,
                                                           fps: rate, slow: slow, hdr: bright, prores: raw, sound: sound) : nil
                self.recorder?.onFailure = {
                    DispatchQueue.main.async {
                        self.stopRecording()
                        self.problem = "Quay bị gián đoạn. App đã giữ lại phần quay được."
                    }
                }
                if self.recorder == nil {
                    DispatchQueue.main.async {
                        self.stopRecording()
                        self.problem = "Không quay được ở mức này. Thử tắt HDR hoặc ProRes."
                    }
                }
            }
        }
    }
}

// MARK: Từng khung hình

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioOutput {
            recorder?.appendAudio(buffer)
            return
        }
        guard let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        let now = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer))
        let state = process(pixels, at: now)
        let out = styler.apply(buffer, style: state.style, amount: state.amount)
        recorder?.appendVideo(out)
        frameCount += 1
        latest = CMSampleBufferGetImageBuffer(out)
        if state.hush || state.quiet > 0 { return }
        // Hệ thống đang tự vẽ khung ngắm thì chỉ giữ sẵn một khung mới để đổi qua lại không bị trống
        let every = state.native ? state.showEvery * 10 : state.showEvery
        if frameCount % every == 0 || state.reveal { show(out) }
        if state.reveal { DispatchQueue.main.async { self.endSwitch() } }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput, recorder != nil { dropped += 1 }
    }

    private func process(_ pixels: CVPixelBuffer, at now: Double) -> Shared {
        frameSize = PixelAccess.size(pixels)

        let state: Shared = lock.withLock {
            var copy = shared
            shared.probe = nil
            if shared.skip > 0 { shared.skip -= 1 }
            if !shared.hush, shared.quiet > 0 {
                shared.quiet -= 1
                if shared.quiet == 0 { copy.quiet = 0; copy.reveal = true }
            }
            return copy
        }
        let z = state.zoom
        if let p = state.probe {
            let f = PixelAccess.find(pixels, x: p.x, y: p.y, half: state.probeHalf, zoom: z)
            DispatchQueue.main.async {
                self.spots.append(Spot(x: f?.x ?? Double(p.x), y: f?.y ?? Double(p.y)))
                self.selected = self.spots.count - 1
                self.save()
                if self.spots.count == 1, self.mode == .video { self.reload() }   // tắt chống rung điện tử
            }
        }
        // Chấm tím chỉ hiện khi thiếu sáng. Thấy 5 lần liền ở cùng chỗ mới chốt vị trí.
        if state.refine, state.skip == 0, frameCount % 6 == 0, let first = state.spots.first {
            if let f = PixelAccess.find(pixels, x: first.x, y: first.y, half: 0.012, zoom: z) {
                let near = hypot(f.x - first.x, f.y - first.y) < 0.002
                coreHits = near ? coreHits + 1 : 0
                let done = coreHits >= 5
                DispatchQueue.main.async {
                    guard let i = self.spots.firstIndex(where: { $0.id == first.id }) else { return }
                    self.spots[i].x = f.x
                    self.spots[i].y = f.y
                    if done {
                        self.save()
                        self.lock.withLock { self.shared.refine = false }
                    } else {
                        self.sync()
                    }
                }
            } else {
                coreHits = 0
            }
        }
        if !state.raw {
            // Không nhớ gì giữa các cảnh, để không áp nhầm phần học từ cảnh trước
            PixelAccess.heal(pixels, flaws: Flaws(spots: state.spots, halo: state.halo), zoom: z, memory: memory)
        }
        if state.guardOn, state.skip == 0, exposure.wants(now), let l = PixelAccess.light(pixels) {
            let bias = exposure.look(l, taken: now, clock: CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())))
            if abs(bias - state.guardBias) > 0.001 {
                lock.withLock { shared.guardBias = bias }
                applyBias()
            }
        }
        return state
    }

    private func show(_ buffer: CMSampleBuffer) {
        if let list = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true), CFArrayGetCount(list) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue!).toOpaque())
        }
        let renderer = display.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
        renderer.enqueue(buffer)
        // Nền mờ: một tấm hình bé xíu đổi vài lần mỗi giây, nhẹ hơn làm mờ trực tiếp rất nhiều
        let t = ProcessInfo.processInfo.systemUptime
        if t - lastBack > 0.4, let p = CMSampleBufferGetImageBuffer(buffer), let small = StyleRenderer.tiny(p) {
            lastBack = t
            DispatchQueue.main.async {
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.4)
                self.glow.contents = small
                CATransaction.commit()
            }
        }
    }
}

final class PhotoJob: NSObject, AVCapturePhotoCaptureDelegate {
    private let onShutter: () -> Void
    private let onTaken: () -> Void
    private let onPhoto: (Data) -> Void
    private let onDone: (Bool, URL?) -> Void
    private var got = false
    private var movie: URL?

    init(onShutter: @escaping () -> Void, onTaken: @escaping () -> Void, onPhoto: @escaping (Data) -> Void, onDone: @escaping (Bool, URL?) -> Void) {
        self.onShutter = onShutter
        self.onTaken = onTaken
        self.onPhoto = onPhoto
        self.onDone = onDone
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        onShutter()
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        onTaken()
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else { return }
        got = true
        onPhoto(data)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL,
                     duration: CMTime, photoDisplayTime: CMTime,
                     resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        if error == nil { movie = outputFileURL }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        onDone(got, movie)
    }
}
