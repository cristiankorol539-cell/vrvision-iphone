import AVFoundation
import simd

struct CameraFrame {
    let pixels: CVPixelBuffer
    let time: Double // the phone's clock, the same as the motion sensor's
    let lens: Lens
}

struct DepthFrame {
    let map: DepthMap
    let time: Double
    let lens: Lens
    let toDepth: Rigid // picture camera -> depth camera
    let exact: Bool    // false: nobody knows how far the two are apart
}

enum LidarChoice: String, CaseIterable {
    case auto, on, off
    var title: String {
        switch self {
        case .auto: return "Авто"
        case .on: return "С лидаром"
        case .off: return "Без лидара"
        }
    }
}

/// What this iPhone has.
enum Phone {
    static let wide = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
    static let usual = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    static let tele = AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back)
    static let lidar = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back)

    static func together(_ devices: [AVCaptureDevice?]) -> Bool {
        let wanted = Set(devices.compactMap { $0 })
        guard wanted.count == devices.count, AVCaptureMultiCamSession.isMultiCamSupported else { return false }
        let search = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera, .builtInLiDARDepthCamera],
            mediaType: .video, position: .back
        )
        return search.supportedMultiCamDeviceSets.contains { wanted.isSubset(of: $0) }
    }

    /// The names are only for showing: whether there is a LiDAR is asked from the phone itself.
    static let name: String = {
        var info = utsname()
        uname(&info)
        let code = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let known = [
            "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
            "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
            "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
            "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
            "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
        ]
        return known[code] ?? code
    }()
}

private struct Trouble: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Opens the best set of cameras that this phone allows, and falls back when it does not work.
final class Cameras: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureDepthDataOutputDelegate {
    enum Plan: String {
        case wideAndLidar = "0,5× + лидар"
        case lidarOnly = "1× + лидар"
        case wideOnly = "0,5× без лидара"
        case usualOnly = "1× без лидара"
        var hasLidar: Bool { self == .wideAndLidar || self == .lidarOnly }
    }

    private struct Quality { let width: Int32; let rate: Double }
    private static let qualities = [
        Quality(width: 1920, rate: 60), Quality(width: 1920, rate: 30),
        Quality(width: 1280, rate: 30), Quality(width: 640, rate: 30),
    ]

    var onFrame: ((CameraFrame) -> Void)?
    var onDepth: ((DepthFrame) -> Void)?
    var onCloser: ((CameraFrame) -> Void)? // the 1x camera, for the binoculars
    /// Called on the main thread: what runs now (nil = nothing works) and what went wrong before.
    var onPlan: ((Plan?, String) -> Void)?

    private let control = DispatchQueue(label: "cameras.control")
    private let videoQueue = DispatchQueue(label: "cameras.video", qos: .userInteractive)
    private let depthQueue = DispatchQueue(label: "cameras.depth", qos: .userInteractive)
    private var session: AVCaptureSession?
    private var clock: CMClock?
    private var plans: [Plan] = []
    private var notes: [String] = []
    private var picture: AVCaptureDevice?
    private var toDepth = Rigid()
    private var watching: [NSObjectProtocol] = []
    private let closerQueue = DispatchQueue(label: "cameras.closer", qos: .userInitiated)
    private var closerOutput: AVCaptureVideoDataOutput?
    private var closerLink: AVCaptureConnection?
    private var closerWanted = false
    private var inDark = false, helped = false
    private var limit: Double?, limitAt = 0.0 // how long one picture may take; when it was last looked at, only on the video queue
    private var restarts: [Double] = [] // when the camera had to be started again
    private var running: (plan: Plan, quality: Int)?
    private var hot = false
    private var pressure: NSKeyValueObservation?

    #if targetEnvironment(simulator)
    /// The build machine has no camera: a painted room instead, to see the windows in it.
    private func pretend() {
        let width = 960, height = 720, night = ProcessInfo.processInfo.environment["LOOK"] == "dark"
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as [CFString: Any] as CFDictionary, &made)
        guard let pixels = made else { return }
        CVPixelBufferLockBaseAddress(pixels, [])
        if let base = CVPixelBufferGetBaseAddress(pixels) {
            let row = CVPixelBufferGetBytesPerRow(pixels)
            for y in 0..<height {
                let line = (base + y * row).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    let floor = y > 470, tile = (x / 80 + y / 80) % 2 == 0
                    let light = floor ? (tile ? 120 : 95) : 150 + (x * 60 / width) - y / 12
                    let shelf = y > 200 && y < 230 && x > 120 && x < 420
                    // At night: hardly any light, a lamp, and grain.
                    let lamp = night && (x - 700) * (x - 700) + (y - 180) * (y - 180) < 900
                    func dot(_ value: Int) -> UInt8 { UInt8(max(0, min(255, lamp ? 250 : night ? value * 7 / 100 + Int.random(in: -4...4) : value))) }
                    line[x * 4] = dot(shelf ? 60 : light - 25)
                    line[x * 4 + 1] = dot(shelf ? 95 : light - 6)
                    line[x * 4 + 2] = dot(shelf ? 140 : light + 8)
                    line[x * 4 + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        DispatchQueue.main.async { self.onPlan?(.wideOnly, "нарисованная комната") }
        onFrame?(CameraFrame(pixels: pixels, time: CMClock.hostTimeClock.time.seconds, lens: Lens(fieldOfView: 104, aspect: 4.0 / 3)))
    }
    #endif

    func start(_ choice: LidarChoice) {
        #if targetEnvironment(simulator)
        pretend()
        #endif
        control.async { [self] in
            plans = []
            notes = []
            if choice != .off, Phone.lidar != nil {
                plans.append(.wideAndLidar)
                if choice == .on { plans.append(.lidarOnly) } // the narrow picture only when asked for
            } else if choice == .on {
                notes.append("лидара в этом iPhone нет")
            }
            plans += [.wideOnly, .usualOnly]
            next()
        }
    }

    func closer(_ on: Bool) {
        control.async { [self] in
            closerWanted = on
            closerLink?.isEnabled = on
        }
    }

    /// In the dark: fewer pictures, and each of them gets more light. help: also a lighter picture than usual.
    func dark(_ on: Bool, help: Bool) {
        control.async { [self] in
            let light = on && help
            guard on != inDark || light != helped else { return }
            inDark = on
            helped = light
            self.light()
        }
    }

    /// How the camera takes its pictures now.
    var exposure: (seconds: Double, sensitivity: Float)? { picture.map { ($0.exposureDuration.seconds, $0.iso) } }

    private func light() {
        guard let picture, let range = picture.activeFormat.videoSupportedFrameRateRanges.first, (try? picture.lockForConfiguration()) != nil else { return }
        let slowest: Double = inDark ? 24 : 30
        if range.minFrameRate <= slowest { picture.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: Int32(slowest)) }
        if picture.isLowLightBoostSupported { picture.automaticallyEnablesLowLightBoostWhenAvailable = inDark }
        picture.setExposureTargetBias(helped ? min(2, picture.maxExposureTargetBias) : 0)
        if inDark, limit != nil { limit = nil; picture.activeMaxExposureDuration = .invalid }
        // A hand before the camera must not make the whole room blurred.
        if picture.isAutoFocusRangeRestrictionSupported { picture.autoFocusRangeRestriction = .far }
        if picture.isSmoothAutoFocusSupported { picture.isSmoothAutoFocusEnabled = true }
        if picture.isFocusModeSupported(.continuousAutoFocus) { picture.focusMode = .continuousAutoFocus }
        picture.unlockForConfiguration()
    }

    /// The shorter a picture is taken, the less is smeared when the head turns.
    private func quicken() {
        guard let picture, !inDark else { return }
        let format = picture.activeFormat
        let wanted = Shutter.limit(seconds: picture.exposureDuration.seconds, sensitivity: picture.iso, limit: limit, most: format.maxISO)
        guard wanted != limit else { return }
        let next = wanted.map { CMTime(seconds: $0, preferredTimescale: 60_000) }
        if let next, next <= format.minExposureDuration || next >= format.maxExposureDuration { return }
        guard (try? picture.lockForConfiguration()) != nil else { return }
        picture.activeMaxExposureDuration = next ?? .invalid
        picture.unlockForConfiguration()
        limit = wanted
    }

    /// A phone under pressure switches its camera off. Fewer pictures in time, and it need not.
    private func watchPressure() {
        pressure = picture?.observe(\.systemPressureState, options: [.initial, .new]) { [weak self] device, _ in
            let level = device.systemPressureState.level, now = level == .serious || level == .critical || level == .shutdown
            self?.control.async {
                guard let self, now != self.hot, let picture = self.picture, let running = self.running, (try? picture.lockForConfiguration()) != nil else { return }
                self.hot = now
                let rate = Self.qualities[running.quality].rate
                picture.activeVideoMinFrameDuration = CMTime(value: 1, timescale: Int32(now ? min(30, rate) : rate))
                picture.unlockForConfiguration()
            }
        }
    }

    func stop() {
        control.async { [self] in
            plans = []
            close()
        }
    }

    private func close() {
        for one in watching { NotificationCenter.default.removeObserver(one) }
        watching = []
        pressure = nil
        hot = false
        running = nil
        session?.stopRunning()
        session = nil
        closerOutput = nil
        closerLink = nil
    }

    /// Tries the remaining sets of cameras one after another.
    private func next() {
        close()
        while !plans.isEmpty {
            let plan = plans.removeFirst()
            var reason = "не подошёл ни один режим"
            for quality in Self.qualities.indices {
                do { try begin(plan, quality); return } catch { reason = error.localizedDescription }
            }
            notes.append("\(plan.rawValue): \(reason)")
        }
        let text = notes.joined(separator: "; ")
        DispatchQueue.main.async { self.onPlan?(nil, text) }
    }

    private func begin(_ plan: Plan, _ quality: Int) throws {
        let made = try build(plan, Self.qualities[quality])
        limit = nil
        if let picture, (try? picture.lockForConfiguration()) != nil { // the time before may have left its limit
            picture.activeMaxExposureDuration = .invalid
            picture.unlockForConfiguration()
        }
        session = made
        clock = made.synchronizationClock
        running = (plan, quality)
        watch(made, plan)
        made.startRunning()
        clock = made.synchronizationClock
        light()
        watchPressure()
        tell(plan, Self.qualities[quality])
    }

    /// The camera has stopped. First the same one again: another camera would be another picture.
    private func again(_ made: AVCaptureSession, _ plan: Plan, _ reason: String) {
        let now = CMClock.hostTimeClock.time.seconds, quality = running?.quality ?? 0
        restarts = restarts.filter { now - $0 < 60 } + [now]
        switch restarts.count {
        case 1: made.startRunning()
        case 2, 3:
            close()
            control.asyncAfter(deadline: .now() + 0.4) { [self] in
                guard session == nil else { return }
                do { try begin(plan, quality) } catch { next() }
            }
        default:
            restarts = []
            notes.append("\(plan.rawValue): \(reason)")
            next()
        }
    }

    private func tell(_ plan: Plan, _ quality: Quality) {
        var parts = notes
        if let format = picture?.activeFormat {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            parts.append("\(size.width)×\(size.height), \(Int(quality.rate)) к/с")
        }
        if let multi = session as? AVCaptureMultiCamSession {
            parts.append(String(format: "нагрузка %.2f / %.2f", multi.hardwareCost, multi.systemPressureCost))
            parts.append(closerLink == nil ? "бинокль обычный" : "бинокль чёткий")
            parts.append(toDepth == Rigid() ? "сдвиг камер неизвестен" : String(format: "сдвиг камер %.0f мм", length(toDepth.shift) * 1000))
        }
        let text = parts.joined(separator: "; ")
        DispatchQueue.main.async { self.onPlan?(plan, text) }
    }

    private func watch(_ made: AVCaptureSession, _ plan: Plan) {
        let failed = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification, object: made, queue: nil
        ) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            self?.control.async {
                guard let self, self.session === made else { return }
                if error?.code == AVError.Code.mediaServicesWereReset.rawValue { made.startRunning(); return } // not the camera's fault
                self.again(made, plan, error?.localizedDescription ?? "камера остановилась")
            }
        }
        watching.append(failed)
        // Another app had the camera, or a call came in: go on as soon as it is free.
        let back = NotificationCenter.default.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: made, queue: nil) { [weak self] _ in
            self?.control.async { if let self, self.session === made, !made.isRunning { made.startRunning() } }
        }
        watching.append(back)
    }

    // MARK: Building a session

    private func build(_ plan: Plan, _ quality: Quality) throws -> AVCaptureSession {
        let several = plan == .wideAndLidar
        closerOutput = nil
        closerLink = nil
        if several, !Phone.together([Phone.wide, Phone.lidar]) { throw Trouble("эти камеры не включаются вместе") }
        let wanted: AVCaptureDevice?
        switch plan {
        case .wideAndLidar, .wideOnly: wanted = Phone.wide
        case .lidarOnly: wanted = Phone.lidar
        case .usualOnly: wanted = Phone.usual
        }
        guard let main = wanted else { throw Trouble("нет такой камеры") }
        try setFormat(main, quality, several: several, depth: plan == .lidarOnly)
        if several, let lidar = Phone.lidar {
            try setFormat(lidar, Quality(width: quality.width, rate: 30), several: true, depth: true)
        }

        let made: AVCaptureSession = several ? AVCaptureMultiCamSession() : AVCaptureSession()
        made.beginConfiguration()
        do {
            if !several { made.sessionPreset = .inputPriority }
            let input = try add(main, to: made)

            let video = AVCaptureVideoDataOutput()
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            video.alwaysDiscardsLateVideoFrames = true
            video.setSampleBufferDelegate(self, queue: videoQueue)
            let link = try connect(input, .video, to: video, in: made)
            if link.isCameraIntrinsicMatrixDeliverySupported { link.isCameraIntrinsicMatrixDeliveryEnabled = true }

            if plan.hasLidar, let lidar = Phone.lidar {
                let source = several ? try add(lidar, to: made) : input
                let depth = AVCaptureDepthDataOutput()
                depth.isFilteringEnabled = false // smoothing over time would smear a moving finger
                depth.alwaysDiscardsLateDepthData = true
                depth.setDelegate(self, callbackQueue: depthQueue)
                try connect(source, .depthData, to: depth, in: made)
                if several {
                    // The same camera gives a sharper picture for the binoculars. They work without it too.
                    let closer = AVCaptureVideoDataOutput()
                    closer.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                    closer.alwaysDiscardsLateVideoFrames = true
                    closer.setSampleBufferDelegate(self, queue: closerQueue)
                    if let link = try? connect(source, .video, to: closer, in: made) {
                        if link.isCameraIntrinsicMatrixDeliverySupported { link.isCameraIntrinsicMatrixDeliveryEnabled = true }
                        link.isEnabled = closerWanted
                        closerOutput = closer
                        closerLink = link
                    }
                }
            }
        } catch {
            made.commitConfiguration()
            throw error
        }
        made.commitConfiguration()
        // The room's picture matters more than the binoculars.
        if let multi = made as? AVCaptureMultiCamSession, multi.hardwareCost > 1, let extra = closerOutput {
            multi.removeOutput(extra)
            closerOutput = nil
            closerLink = nil
        }
        if let multi = made as? AVCaptureMultiCamSession, multi.hardwareCost > 1 { throw Trouble("слишком тяжело для телефона") }

        picture = main
        // The LiDAR camera is made of two, and the phone tells no position for such ones. Its depth
        // belongs to the picture of the 1x camera, so that is the one to ask for.
        toDepth = Rigid()
        for other in [Phone.lidar, Phone.usual] where several && toDepth == Rigid() { toDepth = Self.shift(from: main, to: other) }
        return made
    }

    private func add(_ device: AVCaptureDevice, to made: AVCaptureSession) throws -> AVCaptureDeviceInput {
        let input = try AVCaptureDeviceInput(device: device)
        guard made.canAddInput(input) else { throw Trouble("камера не добавляется") }
        made.addInputWithNoConnections(input)
        return input
    }

    @discardableResult
    private func connect(_ input: AVCaptureDeviceInput, _ kind: AVMediaType, to output: AVCaptureOutput, in made: AVCaptureSession) throws -> AVCaptureConnection {
        guard made.canAddOutput(output) else { throw Trouble("поток не добавляется") }
        made.addOutputWithNoConnections(output)
        let ports = input.ports(for: kind, sourceDeviceType: input.device.deviceType, sourceDevicePosition: input.device.position)
        guard let port = ports.first else { throw Trouble("у камеры нет такого потока") }
        let link = AVCaptureConnection(inputPorts: [port], output: output)
        guard made.canAddConnection(link) else { throw Trouble("поток не подключается") }
        made.addConnection(link)
        return link
    }

    private func setFormat(_ device: AVCaptureDevice, _ quality: Quality, several: Bool, depth: Bool) throws {
        let pictureKinds = [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        let good = device.formats.filter { format in
            CMVideoFormatDescriptionGetDimensions(format.formatDescription).width <= quality.width
                && pictureKinds.contains(CMFormatDescriptionGetMediaSubType(format.formatDescription))
                && (!several || format.isMultiCamSupported)
                && (!depth || Self.depthFormat(of: format) != nil)
                && format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= quality.rate }
        }
        // 4:3 shows the most of the room up and down.
        func rank(_ format: AVCaptureDevice.Format) -> (Int, Int32) {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let tall = abs(Double(size.width) / Double(size.height) - 4.0 / 3) < 0.02
            return (tall ? 1 : 0, size.width)
        }
        guard let best = good.max(by: { rank($0) < rank($1) }) else { throw Trouble("нет подходящего режима съёмки") }

        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        device.activeFormat = best
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: Int32(quality.rate))
        device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30) // in the dark it may slow down
        if device.isGeometricDistortionCorrectionSupported { device.isGeometricDistortionCorrectionEnabled = true }
        if depth, let format = Self.depthFormat(of: best) { device.activeDepthDataFormat = format }
    }

    private static func depthFormat(of format: AVCaptureDevice.Format) -> AVCaptureDevice.Format? {
        let kinds = [kCVPixelFormatType_DepthFloat16, kCVPixelFormatType_DepthFloat32]
        return format.supportedDepthDataFormats
            .filter { kinds.contains(CMFormatDescriptionGetMediaSubType($0.formatDescription)) }
            .max { CMVideoFormatDescriptionGetDimensions($0.formatDescription).width < CMVideoFormatDescriptionGetDimensions($1.formatDescription).width }
    }

    private static func shift(from: AVCaptureDevice, to: AVCaptureDevice?) -> Rigid {
        guard let to, let data = AVCaptureDevice.extrinsicMatrix(from: from, to: to) else { return Rigid() }
        var matrix = simd_float4x3()
        guard data.count == MemoryLayout<simd_float4x3>.size else { return Rigid() }
        _ = withUnsafeMutableBytes(of: &matrix) { data.copyBytes(to: $0) }
        return Rigid(apple: matrix)
    }

    // MARK: What the cameras deliver

    private func phoneTime(_ time: CMTime) -> Double {
        guard let clock else { return time.seconds }
        return clock.convertTime(time, to: CMClock.hostTimeClock).seconds
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let size = Vec2(Float(CVPixelBufferGetWidth(pixels)), Float(CVPixelBufferGetHeight(pixels)))
        let closer = output === closerOutput
        var lens = Lens(fieldOfView: Self.fieldOfView(closer ? Phone.lidar : picture), aspect: size.x / size.y)
        if let data = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, attachmentModeOut: nil) as? Data,
           data.count == MemoryLayout<simd_float3x3>.size {
            var matrix = simd_float3x3()
            _ = withUnsafeMutableBytes(of: &matrix) { data.copyBytes(to: $0) }
            lens = Lens(matrix: matrix, size: size)
        }
        let frame = CameraFrame(pixels: pixels, time: phoneTime(CMSampleBufferGetPresentationTimeStamp(sampleBuffer)), lens: lens)
        if !closer, frame.time - limitAt > 0.5 { limitAt = frame.time; control.async { [weak self] in self?.quicken() } }
        if closer { onCloser?(frame) } else { onFrame?(frame) }
    }

    private static func fieldOfView(_ device: AVCaptureDevice?) -> Float {
        guard let device else { return 100 }
        let angle = device.isGeometricDistortionCorrectionEnabled
            ? device.activeFormat.geometricDistortionCorrectedVideoFieldOfView : device.activeFormat.videoFieldOfView
        return angle > 1 ? angle : 100
    }

    func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData, timestamp: CMTime, connection: AVCaptureConnection) {
        let data = depthData.depthDataType == kCVPixelFormatType_DepthFloat32 ? depthData : depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let pixels = data.depthDataMap
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        var metres = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = (base + y * rowBytes).assumingMemoryBound(to: Float.self)
            for x in 0..<width where row[x].isFinite && row[x] > 0.05 { metres[y * width + x] = row[x] }
        }

        let aspect = Float(width) / Float(height)
        var lens = Lens(fieldOfView: Phone.lidar?.activeFormat.videoFieldOfView ?? 70, aspect: aspect)
        if let known = data.cameraCalibrationData {
            let size = known.intrinsicMatrixReferenceDimensions
            lens = Lens(matrix: known.intrinsicMatrix, size: Vec2(Float(size.width), Float(size.height)))
        }
        onDepth?(DepthFrame(map: DepthMap(width: width, height: height, metres: metres), time: phoneTime(timestamp), lens: lens, toDepth: toDepth, exact: toDepth != Rigid()))
    }
}
