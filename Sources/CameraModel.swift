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

final class CameraModel: NSObject, ObservableObject {
    @Published var mode: Mode = .photo
    @Published var zoom: Double = 1
    @Published var stops: [Double] = [1]
    @Published var isFront = false
    @Published var flash: AVCaptureDevice.FlashMode = .auto
    @Published var timer = 0
    @Published var live = Setting.bool("live", true) { didSet { Setting.set("live", live) } }
    @Published var full48 = Setting.bool("full48", false) { didSet { Setting.set("full48", full48) } }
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
    @Published var blink = false

    let display = AVSampleBufferDisplayLayer()
    let backdrop = AVSampleBufferDisplayLayer()   // nền mờ phủ kín màn hình

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let frameQueue = DispatchQueue(label: "camera.frames")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()

    // Chỉ dùng trên sessionQueue
    private var input: AVCaptureDeviceInput?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var jobs: [Int64: PhotoJob] = [:]
    private var usesHDR = false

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
    }
    private let lock = NSLock()
    private var shared = Shared()

    // Chỉ dùng trên frameQueue
    private var recorder: Recorder?
    private var frameSize = (w: 0, h: 0)
    private var frameCount = 0
    private var dropped = 0
    private let memory = HealMemory()
    private let haloMemory = HaloMemory()
    private var coreHits = 0
    private var lastSaved: Halo?

    private var backLenses: [Lens] = []
    private var frontLens: Lens?
    private var lens: Lens?
    private var clock: Timer?
    private var countTask: Task<Void, Never>?
    private var configured = false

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
        sessionQueue.async { self.setUpOutputs() }
        select(first, zoom: first.base)
    }

    /// Cuộc gọi, app khác giành camera, hoặc lỗi hệ thống
    private func watch() {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.isRecording { self.toggleRecording() }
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
    }

    /// Máy giả lập không có camera: chiếu khung hình giả để xem bố cục
    func demo(_ m: Mode) {
        mode = m
        stops = [0.5, 1, 2, 3]
        zoom = 3
        isReady = true
        message = ""
        if let b = PipelineTest.demoFrame(wide: m.isVideo) {
            frameCount = 0
            show(b)
        }
    }

    func resume() {
        guard configured else { return }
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
        backLenses = list
        if let d = device(.builtInWideAngleCamera, .front) { frontLens = Lens(id: "front", device: d, base: 1) }
        var s = Set(list.map { $0.base })
        if list.contains(where: { $0.base == 1 }) { s.insert(2) }
        stops = s.sorted()
    }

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
    private var haloKey: String { "halo2." + (lens?.id ?? "") + "." + (mode == .portrait ? Mode.photo : mode).rawValue }
    private func savedSpots(_ k: String) -> [Spot]? {
        UserDefaults.standard.data(forKey: k).flatMap { try? JSONDecoder().decode([Spot].self, from: $0) }
    }

    private func select(_ next: Lens, zoom total: Double) {
        lens = next
        zoom = total
        selected = 0
        var refine = false
        if let saved = savedSpots(key) {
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
            halo = UserDefaults.standard.data(forKey: haloKey).flatMap { try? JSONDecoder().decode(Halo.self, from: $0) }
                ?? (mode.isVideo ? Halo(x: -0.0763, y: -0.2023) : Halo(x: -0.079, y: -0.2115))
        }
        frameQueue.async {
            self.haloMemory.reset()
            self.coreHits = 0
        }
        let digital = max(1, total / next.base)
        let current = mode
        let rate = mode == .slow ? slowFps : fps
        let wide = mode == .video && fourK ? 3840 : 1920
        let full = mode == .photo && full48 && next.id == "wide"
        let wantsLive = mode == .photo && live && !full
        let wantsHDR = mode == .video && hdr
        let hold = spots.isEmpty && halo == nil   // chống rung điện tử làm chấm chạy, chỉ bật khi ống kính sạch
        isReady = false
        lock.withLock {
            shared.spots = spots
            shared.halo = halo
            shared.zoom = digital
            shared.refine = refine
            shared.skip = 20
            shared.showEvery = current == .slow ? max(1, rate / 30) : 1
        }
        sessionQueue.async {
            self.session.beginConfiguration()
            if let old = self.input { self.session.removeInput(old); self.input = nil }
            if let new = try? AVCaptureDeviceInput(device: next.device), self.session.canAddInput(new) {
                self.session.addInput(new)
                self.input = new
            }
            var formatOK = true
            if current.isVideo {
                self.session.sessionPreset = .inputPriority
                self.session.automaticallyConfiguresCaptureDeviceForWideColor = false
                formatOK = self.setFormat(next.device, width: wide, fps: rate, hdr: wantsHDR)
                if formatOK {
                    self.usesHDR = wantsHDR
                } else {
                    self.usesHDR = false
                    formatOK = self.setFormat(next.device, width: 1920, fps: current == .slow ? 120 : 30, hdr: false)
                    DispatchQueue.main.async { self.message = "Ống kính này không hỗ trợ mức đã chọn, đang dùng HD." }
                }
            } else if self.session.canSetSessionPreset(.photo) {
                self.session.automaticallyConfiguresCaptureDeviceForWideColor = true
                self.session.sessionPreset = .photo
                self.usesHDR = false
            }
            self.session.commitConfiguration()

            // Các mục dưới phụ thuộc định dạng vừa chọn nên chỉnh sau khi đã áp dụng
            self.session.beginConfiguration()
            if !current.isVideo { self.setPhotoSize(next.device, full: full) }
            let format = self.usesHDR ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            if self.videoOutput.availableVideoPixelFormatTypes.contains(format) {
                self.videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]
            }
            self.photoOutput.isLivePhotoCaptureEnabled = wantsLive && self.photoOutput.isLivePhotoCaptureSupported
            if let c = self.videoOutput.connection(with: .video) {
                if c.isVideoRotationAngleSupported(0) { c.videoRotationAngle = 0 }
                if c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = current == .video && hold ? .cinematic : .off }
            }
            self.session.commitConfiguration()
            self.rotation = AVCaptureDevice.RotationCoordinator(device: next.device, previewLayer: nil)
            self.applyZoom(digital)
            if !self.session.isRunning { self.session.startRunning() }
            let ok = self.input != nil && formatOK
            DispatchQueue.main.async {
                self.isReady = ok
                if !ok { self.message = "Không bật được ống kính này." }
            }
        }
    }

    /// Chạy trên sessionQueue
    private func setFormat(_ d: AVCaptureDevice, width: Int, fps: Int, hdr: Bool) -> Bool {
        guard let best = FormatPicker.pick(d, width: width, fps: fps, hdr: hdr),
              (try? d.lockForConfiguration()) != nil else { return false }
        d.activeFormat = best
        d.activeColorSpace = hdr ? .HLG_BT2020 : .sRGB
        let step = CMTime(value: 1, timescale: CMTimeScale(fps))
        d.activeVideoMinFrameDuration = step
        d.activeVideoMaxFrameDuration = step
        d.unlockForConfiguration()
        return true
    }

    /// Ảnh lớn nhất ống kính cho phép: 48 MP ở cam chính, 12 MP ở các cam khác. Chạy trên sessionQueue
    private func setPhotoSize(_ d: AVCaptureDevice, full: Bool) {
        let sizes = d.activeFormat.supportedMaxPhotoDimensions.sorted { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
        guard let small = sizes.first(where: { $0.width >= 4000 }) ?? sizes.last, let large = sizes.last else { return }
        photoOutput.maxPhotoDimensions = full ? large : small
    }

    /// Áp dụng lại khi đổi Live Photo, 4K hoặc tốc độ khung hình
    func reload() {
        guard !isRecording, !isBusy, let now = lens else { return }
        select(now, zoom: zoom)
    }

    /// Chạy trên sessionQueue
    private func applyZoom(_ digital: Double) {
        guard let d = input?.device, (try? d.lockForConfiguration()) != nil else { return }
        let z = min(max(CGFloat(digital), d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
        d.videoZoomFactor = z
        d.unlockForConfiguration()
        lock.withLock { shared.zoom = Double(z) }
    }

    func setZoom(_ value: Double) {
        guard !isBusy, let now = lens else { return }
        if isFront {
            let z = min(max(value, 1), 5)
            zoom = z
            sessionQueue.async { self.applyZoom(z) }
            return
        }
        let low = backLenses.first?.base ?? 1
        let high = (backLenses.last?.base ?? 1) * 5
        let total = min(max(value, low), high)
        var next = backLenses.last { $0.base <= total + 0.001 } ?? now
        if isRecording { next = now }   // không đổi ống kính khi đang quay
        if next.id != now.id {
            select(next, zoom: total)
        } else {
            zoom = max(total, now.base)
            let digital = zoom / now.base
            sessionQueue.async { self.applyZoom(digital) }
        }
    }

    func flip() {
        guard !isRecording, !isBusy else { return }
        if isFront {
            guard let back = backLenses.first(where: { $0.base == 1 }) else { return }
            isFront = false
            select(back, zoom: 1)
        } else if let front = frontLens {
            isFront = true
            editing = false
            select(front, zoom: 1)
        }
    }

    func setMode(_ m: Mode) {
        guard m != mode, !isRecording, !isBusy, let now = lens else { return }
        mode = m
        select(now, zoom: zoom)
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
            d.setExposureTargetBias(0, completionHandler: nil)
            d.unlockForConfiguration()
        }
    }

    func setBias(_ v: Float) {
        sessionQueue.async {
            guard let d = self.input?.device, (try? d.lockForConfiguration()) != nil else { return }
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

    private func capture() {
        guard isReady, !isBusy else { return }
        isBusy = true
        if night, mode == .photo { captureNight(); return }
        let list = flaws, wanted = flash, isPortrait = mode == .portrait, strength = blurStrength
        let z = lock.withLock { shared.zoom }
        sessionQueue.async {
            guard self.session.isRunning, let c = self.photoOutput.connection(with: .video), c.isActive else {
                DispatchQueue.main.async { self.isBusy = false; self.message = "Camera chưa sẵn sàng." }
                return
            }
            if let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture, c.isVideoRotationAngleSupported(angle) {
                c.videoRotationAngle = angle
            }
            let settings = self.makeSettings(.quality)
            if self.photoOutput.isLivePhotoCaptureEnabled {
                settings.livePhotoMovieFileURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString + ".mov")
            }
            if self.photoOutput.supportedFlashModes.contains(wanted) { settings.flashMode = wanted }
            let id = settings.uniqueID
            let job = PhotoJob(onShutter: { DispatchQueue.main.async { self.flashScreen() } }, onDone: { data, movie in
                self.sessionQueue.async { self.jobs[id] = nil }
                self.finish(data, movie: movie, flaws: list, zoom: z, blur: isPortrait ? strength : nil)
            })
            self.jobs[id] = job
            self.photoOutput.capturePhoto(with: settings, delegate: job)
        }
    }

    private var flaws: Flaws { lock.withLock { Flaws(spots: shared.spots, halo: shared.halo) } }

    private func makeSettings(_ quality: AVCapturePhotoOutput.QualityPrioritization) -> AVCapturePhotoSettings {
        let settings: AVCapturePhotoSettings
        if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        } else {
            settings = AVCapturePhotoSettings()
        }
        settings.photoQualityPrioritization = quality
        settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        return settings
    }

    /// Phơi sáng lâu nhiều tấm rồi ghép lại
    private func captureNight() {
        let list = flaws
        let z = lock.withLock { shared.zoom }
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
                self.sessionQueue.async { self.nightShot([], left: 8, flaws: list, zoom: z) }
            }
            d.unlockForConfiguration()
        }
    }

    /// Chạy trên sessionQueue
    private func nightShot(_ done: [Data], left: Int, flaws: Flaws, zoom: Double) {
        if left == 0 || !session.isRunning {
            if let d = input?.device, (try? d.lockForConfiguration()) != nil {
                d.exposureMode = .continuousAutoExposure
                d.unlockForConfiguration()
            }
            DispatchQueue.main.async { self.message = "Đang ghép ảnh…" }
            DispatchQueue.global(qos: .userInitiated).async {
                guard let result = PhotoFixer.night(done, flaws: flaws, zoom: zoom) else { self.report("Chụp đêm chưa được, thử lại."); return }
                self.savePhoto(result, movie: nil, note: "")
            }
            return
        }
        let settings = makeSettings(.speed)
        let id = settings.uniqueID
        let job = PhotoJob(onShutter: {}, onDone: { data, movie in
            if let movie { try? FileManager.default.removeItem(at: movie) }
            self.sessionQueue.async {
                self.jobs[id] = nil
                self.nightShot(data.map { done + [$0] } ?? done, left: left - 1, flaws: flaws, zoom: zoom)
            }
        })
        jobs[id] = job
        photoOutput.capturePhoto(with: settings, delegate: job)
    }

    private func flashScreen() {
        blink = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { self.blink = false }
    }

    private func finish(_ data: Data?, movie: URL?, flaws: Flaws, zoom: Double, blur: Double?) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let data else { self.report("Chụp chưa được, thử lại."); return }
            var note = ""
            var fixed: Data?
            if let blur {
                fixed = PhotoFixer.portrait(data, flaws: flaws, zoom: zoom, strength: blur)
                if fixed == nil { note = "Không tách được chủ thể, đã lưu ảnh thường." }
            }
            if fixed == nil { fixed = PhotoFixer.fix(data, flaws: flaws, zoom: zoom) }
            if fixed == nil { note = "Đã lưu ảnh gốc, chưa xoá được chấm." }
            let final = fixed ?? data
            guard let movie else { self.savePhoto(final, movie: nil, note: note); return }
            let text = note
            Task {
                let clean = await LiveFixer.fixInTime(movie, flaws: flaws, zoom: zoom)
                if clean != movie { try? FileManager.default.removeItem(at: movie) }
                self.savePhoto(final, movie: clean, note: clean == nil ? "Đã lưu ảnh, phần Live bị lỗi." : text)
            }
        }
    }

    /// Lưu vào Ảnh. Nếu Live Photo bị từ chối thì lưu riêng tấm ảnh, để không mất hình.
    private func savePhoto(_ data: Data, movie: URL?, note: String) {
        let small = PhotoFixer.thumbnail(data)
        Library.save(photo: data, movie: movie) { error in
            if error != nil, movie != nil {
                Library.save(photo: data, movie: nil) { again in
                    self.saved(small, note: "Đã lưu ảnh, phần Live bị lỗi.", error: again, backup: { Library.backup(data, name: "heic") })
                }
            } else {
                self.saved(small, note: note, error: error, backup: { Library.backup(data, name: "heic") })
            }
            if let movie { try? FileManager.default.removeItem(at: movie) }
        }
    }

    private func saved(_ small: UIImage?, note: String, error: Library.Problem?, backup: @escaping () -> Bool) {
        guard let error else {
            DispatchQueue.main.async { if let small { self.thumb = small } }
            report(note)
            return
        }
        let kept = backup()
        DispatchQueue.main.async {
            if let small { self.thumb = small }
            self.isBusy = false
            self.problem = error.text + (kept ? " Bản sao nằm trong app Tệp, mục Trên iPhone, thư mục Máy ảnh sạch." : "")
            self.needsPermission = error.denied
        }
    }

    private func report(_ text: String) {
        DispatchQueue.main.async { self.isBusy = false; self.message = text }
    }

    // MARK: Quay

    func toggleRecording() {
        if isRecording {
            isRecording = false
            isBusy = true
            DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = false }
            clock?.invalidate()
            clock = nil
            frameQueue.async {
                guard let r = self.recorder else { self.report("Chưa quay được."); return }
                self.recorder = nil
                let lost = self.dropped
                r.finish { ok in
                    guard ok else { self.report("Quay video bị lỗi."); return }
                    self.saveVideo(r.url, note: lost > 3 ? "Đã lưu video, bị rớt \(lost) khung hình. Thử 30 fps hoặc tắt HDR." : "")
                }
            }
            return
        }
        guard isReady, !isBusy else { return }
        isRecording = true
        seconds = 0
        let rate = mode == .slow ? slowFps : fps
        let slow = mode == .slow ? rate / 30 : 1
        let raw = prores && mode == .video
        DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = true }
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in self.seconds += 1 }
        sessionQueue.async {
            let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture ?? 90
            let bright = self.usesHDR
            self.frameQueue.async {
                let size = self.frameSize
                self.dropped = 0
                self.recorder = size.w > 0 ? try? Recorder(width: size.w, height: size.h, angle: angle, fps: rate, slow: slow, hdr: bright, prores: raw) : nil
                if self.recorder == nil {
                    DispatchQueue.main.async {
                        self.isRecording = false
                        self.clock?.invalidate()
                        self.message = "Không quay được video."
                    }
                }
            }
        }
    }

    private func saveVideo(_ url: URL, note: String) {
        let maker = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        maker.appliesPreferredTrackTransform = true
        maker.maximumSize = CGSize(width: 200, height: 200)
        maker.generateCGImageAsynchronously(for: .zero) { image, _, _ in
            _ = maker   // giữ lại tới khi tạo xong ảnh nhỏ
            let small = image.map { UIImage(cgImage: $0) }
            Library.save(video: url) { error in
                self.saved(small, note: note, error: error, backup: { Library.backup(url) })
                try? FileManager.default.removeItem(at: url)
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
        let every = process(pixels)
        recorder?.appendVideo(buffer)
        frameCount += 1
        if frameCount % every == 0 { show(buffer) }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput, recorder != nil { dropped += 1 }
    }

    /// Chỉnh dần vị trí và độ đậm của quầng theo hình thật, lưu lại khi đã khác đáng kể
    private func learn(_ seen: Halo, from old: Halo) {
        var h = old
        h.x += (seen.x - old.x) * 0.4
        h.y += (seen.y - old.y) * 0.4
        h.strength += (seen.strength - old.strength) * 0.3
        lock.withLock { if shared.halo == old { shared.halo = h } }
        if let s = lastSaved, abs(s.x - h.x) < 0.0005, abs(s.y - h.y) < 0.0005, abs(s.strength - h.strength) < 0.05 { return }
        lastSaved = h
        DispatchQueue.main.async {
            if self.lens?.id == "tele", let data = try? JSONEncoder().encode(h) { UserDefaults.standard.set(data, forKey: self.haloKey) }
        }
    }

    /// Trả về nhịp hiện khung hình lên màn hình
    private func process(_ pixels: CVPixelBuffer) -> Int {
        frameSize = PixelAccess.size(pixels)

        let state: Shared = lock.withLock {
            let copy = shared
            shared.probe = nil
            if shared.skip > 0 { shared.skip -= 1 }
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
            let track = frameCount % 8 == 0
            let list = Flaws(spots: state.spots, halo: state.halo)
            if let seen = PixelAccess.heal(pixels, flaws: list, zoom: z, memory: memory, haloMemory: haloMemory, track: track),
               let old = state.halo {
                learn(seen, from: old)
            }
        }
        return state.showEvery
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
        if frameCount % 3 == 0 {
            let back = backdrop.sampleBufferRenderer
            if back.status == .failed || back.requiresFlushToResumeDecoding { back.flush() }
            back.enqueue(buffer)
        }
    }
}

final class PhotoJob: NSObject, AVCapturePhotoCaptureDelegate {
    private let onShutter: () -> Void
    private let onDone: (Data?, URL?) -> Void
    private var data: Data?
    private var movie: URL?

    init(onShutter: @escaping () -> Void, onDone: @escaping (Data?, URL?) -> Void) {
        self.onShutter = onShutter
        self.onDone = onDone
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        onShutter()
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if error == nil { data = photo.fileDataRepresentation() }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL,
                     duration: CMTime, photoDisplayTime: CMTime,
                     resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        if error == nil { movie = outputFileURL }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        onDone(data, movie)
    }
}
