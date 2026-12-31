import AVFoundation
import Photos
import UIKit

enum Resolution: String, Codable, CaseIterable {
    case uhd = "4K", hd = "1080p"
    var width: Int { self == .uhd ? 3840 : 1920 }
    var height: Int { self == .uhd ? 2160 : 1080 }
}

enum Lens: String, Codable, CaseIterable {
    case ultra = "0,5×", wide = "1×", tele = "3×", front = "Селфі"
    var device: AVCaptureDevice? {
        switch self {
        case .ultra: .default(.builtInUltraWideCamera, for: .video, position: .back)
        case .wide: .default(.builtInWideAngleCamera, for: .video, position: .back)
        case .tele: .default(.builtInTelephotoCamera, for: .video, position: .back)
        case .front: .default(.builtInWideAngleCamera, for: .video, position: .front)
        }
    }
}

struct Settings: Codable, Equatable {
    var resolution = Resolution.uhd
    var fps = 30
    var codec = Codec.proRes
    var lens = Lens.wide
    var bake = true
    var stabilize = true
    var grid = true
    var clipping = false
    var look = Look.normal
    var lutID: String?
    var strength: Float = 1
    var contrast: Float = 0
    var saturation: Float = 0
}

struct Live: Equatable {
    var iso: Float = 0, shutter: Double = 0, focus: Float = 0, temperature: Float = 0, tint: Float = 0
}

/// Стан для екрана — на головному потоці, камера — на sessionQueue, кадри — на videoQueue.
final class Camera: NSObject, ObservableObject {
    @Published var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: "settings") }
            let s = settings, o = oldValue
            if (s.resolution, s.fps, s.codec) != (o.resolution, o.fps, o.codec) || s.lens != o.lens || s.stabilize != o.stabilize { configure() }
            updateColor()
        }
    }
    @Published private(set) var luts: [SavedLUT] = []
    @Published private(set) var live = Live()
    @Published private(set) var recording = false
    @Published private(set) var saving = false
    @Published private(set) var seconds = 0.0
    @Published private(set) var dropped = 0
    @Published private(set) var histogram = Histogram()
    @Published private(set) var audioLevel: Float = -60
    @Published private(set) var freeBytes: Int64 = 0
    @Published private(set) var hot = false
    @Published private(set) var sourceName = ""
    @Published private(set) var modes: Set<String> = []
    @Published private(set) var lenses: [Lens] = []
    @Published private(set) var hasMic = false
    @Published var denied = false
    @Published var message: String?

    // Ручне керування
    @Published var manualExposure = false { didSet { if manualExposure != oldValue { applyExposure() } } }
    @Published var iso: Float = 100 { didSet { if manualExposure { applyExposure() } } }
    @Published var shutter: Double = 1 / 60 { didSet { if manualExposure { applyExposure() } } }
    @Published var bias: Float = 0 { didSet { onDevice { [bias] in $0.setExposureTargetBias(min(max(bias, $0.minExposureTargetBias), $0.maxExposureTargetBias)) } } }
    @Published var manualFocus = false { didSet { if manualFocus != oldValue { applyFocus() } } }
    @Published var focus: Float = 0.8 { didSet { if manualFocus { applyFocus() } } }
    @Published var manualWhite = false { didSet { if manualWhite != oldValue { applyWhite() } } }
    @Published var temperature: Float = 5600 { didSet { if manualWhite { applyWhite() } } }
    @Published var tint: Float = 0 { didSet { if manualWhite { applyWhite() } } }
    @Published var zoom: CGFloat = 1 { didSet { onDevice { [zoom] in $0.videoZoomFactor = min(max(zoom, $0.minAvailableVideoZoomFactor), min(10, $0.maxAvailableVideoZoomFactor)) } } }
    @Published var torch = false { didSet { onDevice { [torch] in if $0.hasTorch { $0.torchMode = torch ? .on : .off } } } }
    @Published private(set) var isoRange: ClosedRange<Float> = 30...3000
    @Published private(set) var hasFocus = true
    @Published private(set) var hasTorch = true

    let processor = Processor()
    private let store = LUTStore()
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "session")
    private let videoQueue = DispatchQueue(label: "video", qos: .userInteractive)
    private let previewQueue = DispatchQueue(label: "preview", qos: .userInitiated)
    private let colorQueue = DispatchQueue(label: "color", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var device: AVCaptureDevice?          // sessionQueue
    private var coordinator: AVCaptureDevice.RotationCoordinator?
    private var observers: [NSKeyValueObservation] = []
    private var ready = false
    private var timer: Timer?
    private weak var layer: CAMetalLayer?
    private var captureAngle: CGFloat = 90, previewAngle: CGFloat = 90
    private var colorVersion = 0

    // Лише для videoQueue
    private var recorder: Recorder?
    private var pending: ClipFormat?
    private var recordBaked = false
    private var audioChannels = 0
    private var frameCount = 0
    // Захищено замком
    private let lock = NSLock()
    private var previewBusy = false
    private var view = (angle: CGFloat(90), mirrored: false)
    private var source = SourceEncoding.sdr

    #if targetEnvironment(simulator)
    private let demo = DemoSource()
    #endif

    override init() {
        settings = UserDefaults.standard.data(forKey: "settings").flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
        super.init()
        luts = store.items
        if let id = settings.lutID, store.load(id) == nil { settings.lutID = nil }
        updateColor()
        updateStorage()
    }

    // MARK: Запуск

    func start() {
        #if targetEnvironment(simulator)
        lenses = [.ultra, .wide, .tele, .front]; sourceName = "ДЕМО"; hasMic = true
        modes = Set(Resolution.allCases.flatMap { r in Codec.allCases.flatMap { c in [24, 25, 30, 60].map { Self.key(r, $0, c) } } })
        live = Live(iso: 100, shutter: 1 / 60, focus: 0.8, temperature: 5600, tint: 7)
        demo.start { [weak self] buffer, time in self?.videoQueue.async { self?.handle(buffer, at: time) } }
        #else
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else { await MainActor.run { denied = true }; return }
            let mic = await AVCaptureDevice.requestAccess(for: .audio)
            await MainActor.run {
                denied = false
                lenses = Lens.allCases.filter { $0.device != nil }
                if !lenses.contains(settings.lens) { settings.lens = .wide }
                hasMic = mic; ready = true
                configure()
                observeSession()
            }
        }
        #endif
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
    }

    func setActive(_ active: Bool) {
        if !active, recording { stopRecording() }
        guard ready else { return }
        sessionQueue.async { [session] in
            if active, !session.isRunning { session.startRunning() } else if !active, session.isRunning { session.stopRunning() }
        }
        if active { updateStorage() }
    }

    private func observeSession() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.recording { self.stopRecording() }
        }
        center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.recording { self.stopRecording() }
            self.sessionQueue.async { self.session.startRunning() }
        }
    }

    static func key(_ r: Resolution, _ fps: Int, _ c: Codec) -> String { "\(r.rawValue)-\(fps)-\(c.rawValue)" }

    private static let p422 = kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
    private static let p420 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

    /// Найкращий режим матриці. ProRes дозволяємо лише там, де сам телефон віддає 4:2:2.
    static func format(_ device: AVCaptureDevice, _ r: Resolution, _ fps: Int, _ codec: Codec) -> AVCaptureDevice.Format? {
        let wanted: [OSType] = codec == .proRes ? [p422] : [p420, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        func rank(_ f: AVCaptureDevice.Format) -> (Int, Int, Int) {
            let type = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            return (wanted.firstIndex(of: type) ?? 99, f.supportedColorSpaces.contains(.HLG_BT2020) ? 0 : 1, f.isVideoBinned ? 1 : 0)
        }
        return device.formats.filter { f in
            let size = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return Int(size.width) == r.width && Int(size.height) == r.height
                && wanted.contains(CMFormatDescriptionGetMediaSubType(f.formatDescription))
                && f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= Double(fps) && Double(fps) <= $0.maxFrameRate }
        }.min { rank($0) < rank($1) }
    }

    private func configure() {
        guard ready, !recording else { return }
        let s = settings
        sessionQueue.async { [self] in
            guard let camera = s.lens.device else { return }
            var available = Set<String>()
            for r in Resolution.allCases { for c in Codec.allCases { for f in [24, 25, 30, 60] where Self.format(camera, r, f, c) != nil { available.insert(Self.key(r, f, c)) } } }

            // Якщо саме такого режиму немає, беремо найближчий
            let options: [(Resolution, Int, Codec)] = [(s.resolution, s.fps, s.codec), (s.resolution, 30, s.codec), (.hd, s.fps, s.codec), (.hd, 30, s.codec),
                                                       (s.resolution, s.fps, .hevc), (s.resolution, 30, .hevc), (.hd, 30, .hevc)]
            guard let pick = options.first(where: { available.contains(Self.key($0.0, $0.1, $0.2)) }), let format = Self.format(camera, pick.0, pick.1, pick.2) else {
                return DispatchQueue.main.async { self.message = "Цей об'єктив не підтримує потрібний формат відео." }
            }

            session.beginConfiguration()
            session.sessionPreset = .inputPriority
            session.automaticallyConfiguresCaptureDeviceForWideColor = false
            if device != camera {
                for input in session.inputs where (input as? AVCaptureDeviceInput)?.device.hasMediaType(.video) == true { session.removeInput(input) }
                if let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) { session.addInput(input) }
            }
            if session.outputs.isEmpty {
                if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, let mic = AVCaptureDevice.default(for: .audio),
                   let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) { session.addInput(input) }
                if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
                if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
                videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
                audioOutput.setSampleBufferDelegate(self, queue: videoQueue)
            }
            device = camera
            var encoding = SourceEncoding.sdr
            if (try? camera.lockForConfiguration()) != nil {
                camera.activeFormat = format
                if format.supportedColorSpaces.contains(.HLG_BT2020) { camera.activeColorSpace = .HLG_BT2020; encoding = .hlg } else { camera.activeColorSpace = .sRGB }
                let duration = CMTime(value: 1, timescale: CMTimeScale(pick.1))
                camera.activeVideoMinFrameDuration = duration
                camera.activeVideoMaxFrameDuration = duration
                if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
                if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
                if camera.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { camera.whiteBalanceMode = .continuousAutoWhiteBalance }
                camera.unlockForConfiguration()
            }
            let native = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let types = videoOutput.availableVideoPixelFormatTypes
            if let type = [native, Self.p422, Self.p420].first(where: types.contains) ?? types.first {
                videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: type]
            }
            if let connection = videoOutput.connection(with: .video) {
                if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
                if connection.isVideoMirroringSupported { connection.automaticallyAdjustsVideoMirroring = false; connection.isVideoMirrored = false }
                if connection.isVideoStabilizationSupported {
                    // .cinematic затримує кадри майже на секунду, і звук розходиться з картинкою на початку кліпу
                    connection.preferredVideoStabilizationMode = s.stabilize && format.isVideoStabilizationModeSupported(.standard) ? .standard : .off
                }
            }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }

            lock.lock(); source = encoding; view.mirrored = s.lens == .front; lock.unlock()
            let name = (encoding == .hlg ? "HDR " : "SDR ") + (native == Self.p422 ? "4:2:2 10 біт" : native == Self.p420 ? "4:2:0 10 біт" : "8 біт")
            let range = format.minISO...format.maxISO
            DispatchQueue.main.async { [self] in
                modes = available; sourceName = name; isoRange = range
                hasFocus = camera.isLockingFocusWithCustomLensPositionSupported
                hasTorch = camera.hasTorch
                manualExposure = false; manualFocus = false; manualWhite = false; bias = 0; zoom = 1; torch = false
                if (pick.0, pick.1, pick.2) != (s.resolution, s.fps, s.codec), settings.lens == s.lens {
                    message = "Тут доступно лише \(pick.0.rawValue) \(pick.1) к/с, \(pick.2.rawValue)."
                    var next = settings
                    (next.resolution, next.fps, next.codec) = pick
                    settings = next
                }
                observeRotation(camera)
                updateColor()
            }
        }
    }

    // MARK: Поворот

    func attach(_ layer: CAMetalLayer) {
        self.layer = layer
        sessionQueue.async { [self] in
            guard let device else { return }
            DispatchQueue.main.async { self.observeRotation(device) }
        }
    }

    private func observeRotation(_ device: AVCaptureDevice) {
        observers.removeAll()
        let c = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        coordinator = c
        observers = [
            c.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] c, _ in
                let angle = c.videoRotationAngleForHorizonLevelPreview
                DispatchQueue.main.async { self?.setPreviewAngle(angle) }
            },
            c.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] c, _ in
                let angle = c.videoRotationAngleForHorizonLevelCapture
                DispatchQueue.main.async { self?.captureAngle = angle }
            }]
    }

    func setPreviewAngle(_ angle: CGFloat) {
        previewAngle = angle
        lock.lock(); view.angle = angle; lock.unlock()
    }

    // MARK: Ручні налаштування

    private func onDevice(_ body: @escaping (AVCaptureDevice) -> Void) {
        sessionQueue.async { [self] in
            guard let device, (try? device.lockForConfiguration()) != nil else { return }
            body(device)
            device.unlockForConfiguration()
        }
    }

    private func applyExposure() {
        let manual = manualExposure, iso = iso, shutter = shutter
        onDevice { d in
            guard manual, d.isExposureModeSupported(.custom) else {
                if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                return
            }
            let f = d.activeFormat
            let time = min(max(shutter, f.minExposureDuration.seconds), min(f.maxExposureDuration.seconds, d.activeVideoMinFrameDuration.seconds))
            d.setExposureModeCustom(duration: CMTime(seconds: time, preferredTimescale: 1_000_000), iso: min(max(iso, f.minISO), f.maxISO))
        }
    }

    private func applyFocus() {
        let manual = manualFocus, focus = focus
        onDevice { d in
            if manual, d.isLockingFocusWithCustomLensPositionSupported { d.setFocusModeLocked(lensPosition: min(max(focus, 0), 1)) }
            else if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
        }
    }

    private func applyWhite() {
        let manual = manualWhite, t = temperature, tint = tint
        onDevice { d in
            guard manual, d.isLockingWhiteBalanceWithCustomDeviceGainsSupported else {
                if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { d.whiteBalanceMode = .continuousAutoWhiteBalance }
                return
            }
            var g = d.deviceWhiteBalanceGains(for: .init(temperature: t, tint: tint))
            let top = d.maxWhiteBalanceGain
            g.redGain = min(max(g.redGain, 1), top); g.greenGain = min(max(g.greenGain, 1), top); g.blueGain = min(max(g.blueGain, 1), top)
            d.setWhiteBalanceModeLocked(with: g)
        }
    }

    /// Точка в кадрі, як його видно на екрані (0…1).
    func focusAt(_ point: CGPoint) {
        let x = settings.lens == .front ? 1 - point.x : point.x, y = point.y
        let p: CGPoint = switch Int(previewAngle) {
        case 90: CGPoint(x: y, y: 1 - x)
        case 180: CGPoint(x: 1 - x, y: 1 - y)
        case 270: CGPoint(x: 1 - y, y: x)
        default: CGPoint(x: x, y: y)
        }
        let focusToo = !manualFocus, exposeToo = !manualExposure
        onDevice { d in
            if focusToo, d.isFocusPointOfInterestSupported { d.focusPointOfInterest = p; if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus } }
            if exposeToo, d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = p; if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure } }
        }
    }

    private func tick() {
        hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        if recording {
            updateStorage()
            if freeBytes < 1_500_000_000 { message = "Місце закінчується, запис зупинено."; stopRecording() }
        }
        #if !targetEnvironment(simulator)
        sessionQueue.async { [self] in
            guard let d = device, session.isRunning else { return }
            let g = d.deviceWhiteBalanceGains, top = d.maxWhiteBalanceGain
            var now = Live(iso: d.iso, shutter: d.exposureDuration.seconds, focus: d.lensPosition)
            if [g.redGain, g.greenGain, g.blueGain].allSatisfy({ $0 >= 1 && $0 <= top }) {
                let w = d.temperatureAndTintValues(for: g)
                now.temperature = w.temperature; now.tint = w.tint
            }
            DispatchQueue.main.async { if self.live != now { self.live = now } }
        }
        #endif
    }

    private func updateStorage() {
        let values = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        freeBytes = values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    var minutesLeft: Int {
        let rate = ClipFormat.bitrate(codec: settings.codec, width: settings.resolution.width, height: settings.resolution.height, fps: settings.fps)
        return Int(Double(max(0, freeBytes - 1_500_000_000)) * 8 / rate / 60)
    }

    // MARK: Колір

    var grade: Grade {
        Grade(look: settings.look, lutID: settings.lutID, lutIsLog: luts.first { $0.id == settings.lutID }?.isLog ?? false,
              strength: settings.strength, contrast: settings.contrast, saturation: settings.saturation)
    }

    private func updateColor() {
        colorVersion += 1
        let version = colorVersion, grade = grade, clipping = settings.clipping
        let lut = settings.lutID.flatMap(store.load)
        lock.lock(); let encoding = source; lock.unlock()
        colorQueue.async { [weak self] in
            // Поки рахували попереднє, повзунок міг поїхати далі
            guard let self, DispatchQueue.main.sync(execute: { version == self.colorVersion }) else { return }
            let record = CubeBuilder.build(source: encoding, grade: grade, lut: lut)
            let preview = clipping ? CubeBuilder.build(source: encoding, grade: grade, lut: lut, markClipping: true) : record
            self.processor.setCubes(record: record, preview: preview)
        }
    }

    func importLUT(_ url: URL) {
        do {
            let item = try store.add(from: url)
            luts = store.items
            settings.lutID = item.id
            message = item.isLog ? "LUT «\(item.name)» додано. Вважаю, що він для Apple Log." : "LUT «\(item.name)» додано."
        } catch { message = error.localizedDescription }
    }

    func setLUT(_ id: String, isLog: Bool) { store.setLog(id, isLog); luts = store.items; updateColor() }

    func removeLUT(_ id: String) {
        if settings.lutID == id { settings.lutID = nil }
        store.remove(id); luts = store.items
    }

    // MARK: Запис

    func toggleRecording() { recording ? stopRecording() : startRecording() }

    private func startRecording() {
        guard !recording, !saving else { return }
        updateStorage()
        guard freeBytes > 2_000_000_000 else { message = "Замало вільного місця на телефоні."; return }
        let s = settings, angle = captureAngle, bake = s.bake && !grade.isNeutral
        lock.lock(); let encoding = source; lock.unlock()
        recording = true; seconds = 0; dropped = 0
        UIApplication.shared.isIdleTimerDisabled = true
        videoQueue.async { [self] in
            recordBaked = bake
            pending = ClipFormat(width: s.resolution.width, height: s.resolution.height, fps: s.fps, codec: s.codec,
                                 hlg: encoding == .hlg && !bake, tenBit: true, rotation: angle, audioChannels: audioChannels)
        }
    }

    private func stopRecording() {
        guard recording else { return }
        recording = false; saving = true
        let task = UIApplication.shared.beginBackgroundTask()
        videoQueue.async { [self] in
            pending = nil
            let finished = recorder
            recorder = nil
            guard let finished else { return done(task, "Кліп занадто короткий.") }
            finished.finish { [self] error in
                if let error {
                    if finished.duration == 0 { try? FileManager.default.removeItem(at: finished.url) }
                    return done(task, "Запис не вдався: \(error.localizedDescription)")
                }
                saveToPhotos(finished.url) { done(task, $0) }
            }
        }
    }

    private func done(_ task: UIBackgroundTaskIdentifier, _ text: String) {
        DispatchQueue.main.async { [self] in
            saving = false; message = text
            UIApplication.shared.isIdleTimerDisabled = false
            updateStorage()
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    private func saveToPhotos(_ url: URL, _ report: @escaping (String) -> Void) {
        #if targetEnvironment(simulator)
        report("Збережено (демо)")
        #else
        let fallback = "Відео лежить у «Файли» → «На iPhone» → «Плівка»: доступу до «Фото» немає або там сталася помилка."
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return report(fallback) }
            PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: options)
            } completionHandler: { ok, _ in report(ok ? "Збережено у «Фото»" : fallback) }
        }
        #endif
    }

    // MARK: Кадри (videoQueue)

    fileprivate func handle(_ buffer: CVPixelBuffer, at time: CMTime) {
        frameCount += 1
        if var format = pending {
            pending = nil
            // Розмір і глибину беремо з самого кадру
            format.width = CVPixelBufferGetWidth(buffer); format.height = CVPixelBufferGetHeight(buffer)
            let type = CVPixelBufferGetPixelFormatType(buffer)
            format.tenBit = recordBaked || type == Self.p422 || type == Self.p420
            let stamp = Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)-\(second: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian)))
            do { recorder = try Recorder(url: URL.documentsDirectory.appending(path: "Plivka_\(stamp).mov"), format: format) } catch {
                DispatchQueue.main.async { self.recording = false; UIApplication.shared.isIdleTimerDisabled = false; self.message = error.localizedDescription }
            }
        }
        if let recorder {
            if let frame = recordBaked ? processor.bake(buffer, chroma422: recorder.format.codec == .proRes) : buffer { recorder.append(frame, at: time) } else { recorder.noteDropped() }
            if recorder.failed { DispatchQueue.main.async { self.stopRecording() } }
            let (duration, lost) = (recorder.duration, recorder.dropped)
            DispatchQueue.main.async { if self.recording { self.seconds = duration; self.dropped = lost } }
        }
        preview(buffer)
    }

    private func preview(_ buffer: CVPixelBuffer) {
        lock.lock()
        let busy = previewBusy, view = view
        if !busy { previewBusy = true }
        lock.unlock()
        guard !busy else { return }  // екран може пропустити кадр, запис — ні
        let wantsHistogram = frameCount % 6 == 0
        let layer = DispatchQueue.main
        layer.async { [self] in
            guard let metal = self.layer else { lock.lock(); previewBusy = false; lock.unlock(); return }
            previewQueue.async { [self] in
                let bars = autoreleasepool { processor.present(buffer, in: metal, rotation: view.angle, mirrored: view.mirrored, wantsHistogram: wantsHistogram) }
                lock.lock(); previewBusy = false; lock.unlock()
                if let bars { DispatchQueue.main.async { self.histogram = bars } }
            }
        }
    }
}

extension Camera: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput {
            if let buffer = CMSampleBufferGetImageBuffer(sample) { handle(buffer, at: sample.presentationTimeStamp) }
            return
        }
        if let d = sample.formatDescription, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(d) { audioChannels = Int(asbd.pointee.mChannelsPerFrame) }
        recorder?.appendAudio(sample)
        let level = connection.audioChannels.map(\.averagePowerLevel).max() ?? -60
        DispatchQueue.main.async { self.audioLevel = max(-60, min(0, level)) }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput { recorder?.noteDropped() }
    }
}
