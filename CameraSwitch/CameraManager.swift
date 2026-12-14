import AVFoundation
import Photos
import SwiftUI
import UIKit

enum TimerOption: Int, CaseIterable, Identifiable {
    case off = 0
    case three = 3
    case ten = 10

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .off: return "Kapalı"
        case .three: return "3s"
        case .ten: return "10s"
        }
    }
}

enum CaptureMode: String, CaseIterable, Identifiable {
    case photo = "FOTOĞRAF"
    case video = "VİDEO"

    var id: String { rawValue }
}

enum VideoResolution: String, CaseIterable, Identifiable {
    case hd = "HD"
    case uhd4K = "4K"

    var id: String { rawValue }

    var sensorDimensions: (width: Int32, height: Int32) {
        switch self {
        case .hd: return (1920, 1080)
        case .uhd4K: return (3840, 2160)
        }
    }

    var portraitOutputSize: (width: Int, height: Int) {
        switch self {
        case .hd: return (1080, 1920)
        case .uhd4K: return (2160, 3840)
        }
    }
}

enum VideoFrameRate: Int, CaseIterable, Identifiable {
    case fps30 = 30
    case fps60 = 60

    var id: Int { rawValue }

    var label: String { "\(rawValue)" }
}

// MARK: - Ses-Görüntü Senkronizasyonlu Video Kayıt Yöneticisi

final class RecordingCoordinator: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "com.cameraswitch.recordingQueue")

    private var assetWriter: AVAssetWriter?
    private var videoWriterInput: AVAssetWriterInput?
    private var audioWriterInput: AVAssetWriterInput?

    private var isRecording = false
    private var isSwitchingCamera = false
    private var lastVideoTimestamp: CMTime = .invalid
    private var totalTimeOffset: CMTime = .zero
    private var currentRecordingURL: URL?

    var sampleBufferQueue: DispatchQueue { queue }

    func startRecording(resolution: VideoResolution) {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mov")

        let size = resolution.portraitOutputSize

        queue.async { [weak self] in
            guard let self else { return }
            do {
                let writer = try AVAssetWriter(outputURL: tempURL, fileType: .mov)

                let videoSettings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.hevc,
                    AVVideoWidthKey: size.width,
                    AVVideoHeightKey: size.height
                ]
                let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                vInput.expectsMediaDataInRealTime = true

                let audioSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVNumberOfChannelsKey: 1,
                    AVSampleRateKey: 44100.0,
                    AVEncoderBitRateKey: 128000
                ]
                let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                aInput.expectsMediaDataInRealTime = true

                if writer.canAdd(vInput) { writer.add(vInput) }
                if writer.canAdd(aInput) { writer.add(aInput) }

                self.assetWriter = writer
                self.videoWriterInput = vInput
                self.audioWriterInput = aInput
                self.currentRecordingURL = tempURL
                self.lastVideoTimestamp = .invalid
                self.totalTimeOffset = .zero
                self.isSwitchingCamera = false
                self.isRecording = true
            } catch {
                print("Video kaydedici başlatılamadı: \(error.localizedDescription)")
            }
        }
    }

    func setCameraSwitching(_ switching: Bool) {
        queue.async { [weak self] in
            self?.isSwitchingCamera = switching
        }
    }

    func stopRecording(completion: @escaping @MainActor () -> Void) {
        queue.async { [weak self] in
            guard let self, self.isRecording else {
                Task { @MainActor in completion() }
                return
            }
            self.isRecording = false

            self.videoWriterInput?.markAsFinished()
            self.audioWriterInput?.markAsFinished()

            self.assetWriter?.finishWriting { [weak self] in
                guard let self, let url = self.currentRecordingURL else {
                    Task { @MainActor in completion() }
                    return
                }

                PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                    if status == .authorized || status == .limited {
                        PHPhotoLibrary.shared().performChanges {
                            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                        } completionHandler: { _, _ in
                            try? FileManager.default.removeItem(at: url)
                        }
                    } else {
                        try? FileManager.default.removeItem(at: url)
                    }
                }

                Task { @MainActor in
                    completion()
                }
            }
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard isRecording,
              let writer = assetWriter,
              CMSampleBufferDataIsReady(sampleBuffer) else { return }

        let isVideo = (output is AVCaptureVideoDataOutput)
        let originalPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        if isSwitchingCamera {
            guard isVideo else { return }

            if lastVideoTimestamp.isValid {
                let rawDuration = CMSampleBufferGetDuration(sampleBuffer)
                let frameDuration = (rawDuration.isValid && rawDuration > .zero)
                    ? rawDuration
                    : CMTime(value: 1, timescale: 60)
                let gap = CMTimeSubtract(CMTimeSubtract(originalPTS, lastVideoTimestamp), frameDuration)
                if gap > .zero {
                    totalTimeOffset = CMTimeAdd(totalTimeOffset, gap)
                }
            }
            isSwitchingCamera = false
        }

        let adjustedPTS = CMTimeSubtract(originalPTS, totalTimeOffset)

        if writer.status == .unknown {
            guard isVideo else { return }
            writer.startWriting()
            writer.startSession(atSourceTime: adjustedPTS)
        }

        guard writer.status == .writing,
              let adjustedBuffer = adjustTimestamp(of: sampleBuffer, to: adjustedPTS) else {
            return
        }

        if isVideo {
            if let vInput = videoWriterInput, vInput.isReadyForMoreMediaData {
                vInput.append(adjustedBuffer)
                lastVideoTimestamp = originalPTS
            }
        } else {
            guard lastVideoTimestamp.isValid else { return }
            if let aInput = audioWriterInput, aInput.isReadyForMoreMediaData {
                aInput.append(adjustedBuffer)
            }
        }
    }

    private func adjustTimestamp(of sampleBuffer: CMSampleBuffer, to newPTS: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)

        var timingInfo = [CMSampleTimingInfo](
            repeating: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid),
            count: count
        )
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timingInfo, entriesNeededOut: &count)

        for i in 0..<count {
            timingInfo[i].presentationTimeStamp = newPTS
            if timingInfo[i].decodeTimeStamp.isValid {
                timingInfo[i].decodeTimeStamp = newPTS
            }
        }

        var adjustedBuffer: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timingInfo,
            sampleBufferOut: &adjustedBuffer
        )
        return adjustedBuffer
    }
}

// MARK: - Ana Kamera Yöneticisi

@MainActor
final class CameraManager: NSObject, ObservableObject {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.cameraswitch.sessionQueue")
    private let recordingCoordinator = RecordingCoordinator()

    private var videoDeviceInput: AVCaptureDeviceInput?
    private var audioDeviceInput: AVCaptureDeviceInput?
    private let photoOutput = AVCapturePhotoOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()

    // Kamera, Çözünürlük, FPS ve Ayna Ayarları
    @Published var currentPosition: AVCaptureDevice.Position = .back
    @Published var isFrontMirrorEnabled: Bool = true
    @Published var flashMode: AVCaptureDevice.FlashMode = .off
    @Published var captureMode: CaptureMode = .photo
    @Published var isRecordingVideo = false
    @Published var selectedResolution: VideoResolution = .uhd4K
    @Published var selectedFrameRate: VideoFrameRate = .fps60
    @Published var connectionRevision: Int = 0
    @Published var permissionError: String?
    @Published var statusMessage: String?

    // Odak ve Parlaklık (EV)
    @Published var focusScreenPoint: CGPoint?
    @Published var showFocusReticle = false
    @Published var exposureBias: Float = 0.0
    @Published var minExposureBias: Float = -4.0
    @Published var maxExposureBias: Float = 4.0
    @Published var isManualFocusEnabled = false
    @Published var lensPosition: Float = 0.5

    // Süre Sayacı ve Çekim
    @Published var timerOption: TimerOption = .off
    @Published var countdownRemaining: Int?
    @Published var lastCapturedImage: UIImage?
    @Published var isCapturing = false

    private var countdownTimer: Timer?
    private var hideReticleWorkItem: DispatchWorkItem?
    private var hideStatusWorkItem: DispatchWorkItem?

    override init() {
        super.init()
        checkPermissionsAndConfigure()
    }

    // MARK: - İzinler ve Oturum Kurulumu

    func checkPermissionsAndConfigure() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            setupSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                Task { @MainActor in
                    if granted {
                        self?.setupSession()
                    } else {
                        self?.permissionError = "Kamera erişim izni reddedildi."
                    }
                }
            }
        default:
            permissionError = "Ayarlar üzerinden kamera izni vermeniz gerekiyor."
        }
    }

    private func setupSession() {
        let position = currentPosition
        let mirrorEnabled = isFrontMirrorEnabled
        let desiredResolution = selectedResolution
        let desiredFPS = selectedFrameRate
        let recordingActive = isRecordingVideo

        sessionQueue.async { [weak self] in
            guard let self else { return }

            guard let device = self.bestDevice(for: position) else { return }

            // Kayıt aktifse ve yeni lens mevcut kayıt çözünürlüğünü desteklemiyorsa geçişi durdur
            if recordingActive && !self.supportsResolution(desiredResolution, on: device) {
                Task { @MainActor in
                    self.showTemporaryStatus("Bu lens \(desiredResolution.rawValue) desteklemediği için kayıt sırasında geçiş yapılamadı.")
                }
                return
            }

            self.session.beginConfiguration()

            if let currentVideo = self.videoDeviceInput {
                self.session.removeInput(currentVideo)
                self.recordingCoordinator.setCameraSwitching(true)
            }

            guard let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                return
            }

            self.session.addInput(input)
            self.videoDeviceInput = input

            // Ses Girişi (Kamera değişimlerinde sabit kalır)
            if self.audioDeviceInput == nil,
               let audioDevice = AVCaptureDevice.default(for: .audio),
               let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
               self.session.canAddInput(audioInput) {
                self.session.addInput(audioInput)
                self.audioDeviceInput = audioInput
            }

            // Çıktılar
            if self.session.outputs.isEmpty {
                if self.session.canAddOutput(self.photoOutput) {
                    self.session.addOutput(self.photoOutput)
                    self.photoOutput.maxPhotoQualityPrioritization = .quality
                }

                self.videoDataOutput.alwaysDiscardsLateVideoFrames = true
                self.videoDataOutput.setSampleBufferDelegate(
                    self.recordingCoordinator,
                    queue: self.recordingCoordinator.sampleBufferQueue
                )
                if self.session.canAddOutput(self.videoDataOutput) {
                    self.session.addOutput(self.videoDataOutput)
                }

                self.audioDataOutput.setSampleBufferDelegate(
                    self.recordingCoordinator,
                    queue: self.recordingCoordinator.sampleBufferQueue
                )
                if self.session.canAddOutput(self.audioDataOutput) {
                    self.session.addOutput(self.audioDataOutput)
                }
            }

            // Önce en yakın oturum profilini seç, ardından kesin formatı kilitle
            if desiredResolution == .uhd4K,
               self.supportsResolution(.uhd4K, on: device),
               self.session.canSetSessionPreset(.hd4K3840x2160) {
                self.session.sessionPreset = .hd4K3840x2160
            } else if self.session.canSetSessionPreset(.hd1920x1080) {
                self.session.sessionPreset = .hd1920x1080
            } else {
                self.session.sessionPreset = .high
            }

            self.applyHardwareMirroring(position: position, mirrorEnabled: mirrorEnabled)

            self.session.commitConfiguration()

            // Kesin Çözünürlük ve FPS Kilidi (commitConfiguration sonrası)
            let applied = self.applyFormat(resolution: desiredResolution, fps: desiredFPS, to: device)

            let minBias = device.minExposureTargetBias
            let maxBias = device.maxExposureTargetBias

            Task { @MainActor in
                self.currentPosition = position
                self.selectedResolution = applied.resolution
                self.selectedFrameRate = applied.fps
                self.minExposureBias = minBias
                self.maxExposureBias = maxBias
                self.exposureBias = 0.0
                self.connectionRevision += 1
            }

            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    // MARK: - Çözünürlük ve FPS Yönetimi

    func toggleResolution() {
        guard !isRecordingVideo else { return }
        let next: VideoResolution = (selectedResolution == .uhd4K) ? .hd : .uhd4K
        selectedResolution = next
        reconfigureCurrentDeviceFormat()
    }

    func toggleFrameRate() {
        guard !isRecordingVideo else { return }
        let next: VideoFrameRate = (selectedFrameRate == .fps60) ? .fps30 : .fps60
        selectedFrameRate = next
        reconfigureCurrentDeviceFormat()
    }

    private func reconfigureCurrentDeviceFormat() {
        let desiredResolution = selectedResolution
        let desiredFPS = selectedFrameRate

        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoDeviceInput?.device else { return }

            self.session.beginConfiguration()
            if desiredResolution == .uhd4K,
               self.supportsResolution(.uhd4K, on: device),
               self.session.canSetSessionPreset(.hd4K3840x2160) {
                self.session.sessionPreset = .hd4K3840x2160
            } else if self.session.canSetSessionPreset(.hd1920x1080) {
                self.session.sessionPreset = .hd1920x1080
            }
            self.session.commitConfiguration()

            let applied = self.applyFormat(resolution: desiredResolution, fps: desiredFPS, to: device)

            Task { @MainActor in
                if applied.resolution != desiredResolution || applied.fps != desiredFPS {
                    self.showTemporaryStatus("Aktif lens en fazla \(applied.resolution.rawValue) \(applied.fps.rawValue) FPS destekliyor.")
                }
                self.selectedResolution = applied.resolution
                self.selectedFrameRate = applied.fps
            }
        }
    }

    private func supportsResolution(_ resolution: VideoResolution, on device: AVCaptureDevice) -> Bool {
        let target = resolution.sensorDimensions
        return device.formats.contains { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return dims.width == target.width && dims.height == target.height
        }
    }

    private func findFormat(resolution: VideoResolution, fps: VideoFrameRate, on device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let target = resolution.sensorDimensions
        let targetFPS = Double(fps.rawValue)

        return device.formats.first { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let matchesSize = (dims.width == target.width && dims.height == target.height)
            let matchesFPS = format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= targetFPS }
            return matchesSize && matchesFPS
        }
    }

    private func applyFormat(
        resolution: VideoResolution,
        fps: VideoFrameRate,
        to device: AVCaptureDevice
    ) -> (resolution: VideoResolution, fps: VideoFrameRate) {
        // 1. İstenen çözünürlük + FPS
        // 2. İstenen çözünürlük + 30 FPS
        // 3. HD + istenen FPS
        // 4. HD + 30 FPS
        let candidates: [(VideoResolution, VideoFrameRate)] = [
            (resolution, fps),
            (resolution, .fps30),
            (.hd, fps),
            (.hd, .fps30)
        ]

        var chosenFormat: AVCaptureDevice.Format?
        var chosenSpec: (resolution: VideoResolution, fps: VideoFrameRate) = (.hd, .fps30)

        for candidate in candidates {
            if let match = findFormat(resolution: candidate.0, fps: candidate.1, on: device) {
                chosenFormat = match
                chosenSpec = candidate
                break
            }
        }

        do {
            try device.lockForConfiguration()
            if let format = chosenFormat {
                device.activeFormat = format
                let duration = CMTime(value: 1, timescale: CMTimeScale(chosenSpec.fps.rawValue))
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
            }
            device.unlockForConfiguration()
        } catch {
            print("Format kilitleme hatası: \(error.localizedDescription)")
        }

        return chosenSpec
    }

    private func bestDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if let device = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: position)
            ?? AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: position)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) {
            return device
        }
        return AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera],
            mediaType: .video,
            position: position
        ).devices.first
    }

    private func applyHardwareMirroring(position: AVCaptureDevice.Position, mirrorEnabled: Bool) {
        let shouldMirror = (position == .front) && mirrorEnabled

        if let videoConnection = videoDataOutput.connection(with: .video) {
            if videoConnection.isVideoRotationAngleSupported(90) {
                videoConnection.videoRotationAngle = 90
            }
            if videoConnection.isVideoMirroringSupported {
                videoConnection.automaticallyAdjustsVideoMirroring = false
                videoConnection.isVideoMirrored = shouldMirror
            }
        }

        if let photoConnection = photoOutput.connection(with: .video) {
            if photoConnection.isVideoRotationAngleSupported(90) {
                photoConnection.videoRotationAngle = 90
            }
            if photoConnection.isVideoMirroringSupported {
                photoConnection.automaticallyAdjustsVideoMirroring = false
                photoConnection.isVideoMirrored = shouldMirror
            }
        }
    }

    // MARK: - Kamera Geçişi ve Ayna Kontrolü

    func switchCamera() {
        cancelCountdown()
        currentPosition = (currentPosition == .back) ? .front : .back
        isManualFocusEnabled = false
        showFocusReticle = false
        setupSession()
    }

    func toggleFrontMirror(_ enabled: Bool) {
        isFrontMirrorEnabled = enabled
        let position = currentPosition

        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.beginConfiguration()
            self.applyHardwareMirroring(position: position, mirrorEnabled: enabled)
            self.session.commitConfiguration()

            Task { @MainActor in
                self.connectionRevision += 1
            }
        }
    }

    // MARK: - Odak ve Parlaklık (EV) Ayarları

    func focusAndExpose(at devicePoint: CGPoint, screenPoint: CGPoint) {
        focusScreenPoint = screenPoint
        showFocusReticle = true
        scheduleReticleFade()

        let manualFocus = isManualFocusEnabled
        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoDeviceInput?.device else { return }
            do {
                try device.lockForConfiguration()

                if device.isFocusPointOfInterestSupported, !manualFocus {
                    device.focusPointOfInterest = devicePoint
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    }
                }

                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                }

                device.setExposureTargetBias(0.0)
                device.unlockForConfiguration()

                Task { @MainActor in
                    self.exposureBias = 0.0
                }
            } catch {
                print("Odak/pozlama hatası: \(error.localizedDescription)")
            }
        }
    }

    func updateExposureBias(_ newValue: Float) {
        let clamped = min(max(newValue, minExposureBias), maxExposureBias)
        exposureBias = clamped
        scheduleReticleFade()

        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoDeviceInput?.device else { return }
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(clamped)
                device.unlockForConfiguration()
            } catch {
                print("Pozlama ayarlama hatası: \(error.localizedDescription)")
            }
        }
    }

    func setManualFocusEnabled(_ enabled: Bool) {
        isManualFocusEnabled = enabled
        if enabled {
            updateManualLensPosition(lensPosition)
        } else {
            resetToContinuousAutoFocus()
        }
    }

    func updateManualLensPosition(_ position: Float) {
        let clamped = min(max(position, 0.0), 1.0)
        lensPosition = clamped

        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoDeviceInput?.device else { return }
            guard device.isLockingFocusWithCustomLensPositionSupported else { return }
            do {
                try device.lockForConfiguration()
                device.setFocusModeLocked(lensPosition: clamped)
                device.unlockForConfiguration()
            } catch {
                print("Manuel odak hatası: \(error.localizedDescription)")
            }
        }
    }

    func resetToContinuousAutoFocus() {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoDeviceInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                device.setExposureTargetBias(0.0)
                device.unlockForConfiguration()

                Task { @MainActor in
                    self.exposureBias = 0.0
                }
            } catch {
                print("Otomatik odak sıfırlama hatası: \(error.localizedDescription)")
            }
        }
    }

    private func scheduleReticleFade() {
        hideReticleWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.25)) {
                self?.showFocusReticle = false
            }
        }
        hideReticleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    private func showTemporaryStatus(_ message: String) {
        hideStatusWorkItem?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            statusMessage = message
        }
        let item = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.25)) {
                self?.statusMessage = nil
            }
        }
        hideStatusWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    // MARK: - Deklanşör, Sayaç ve Video Kayıt

    func triggerPrimaryAction() {
        if countdownRemaining != nil {
            cancelCountdown()
            return
        }

        if captureMode == .video {
            toggleVideoRecording()
            return
        }

        guard timerOption != .off else {
            capturePhotoNow()
            return
        }

        countdownRemaining = timerOption.rawValue
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self, let current = self.countdownRemaining else {
                    timer.invalidate()
                    return
                }

                if current > 1 {
                    self.countdownRemaining = current - 1
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } else {
                    timer.invalidate()
                    self.countdownTimer = nil
                    self.countdownRemaining = nil
                    self.capturePhotoNow()
                }
            }
        }
    }

    func cancelCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownRemaining = nil
    }

    private func toggleVideoRecording() {
        if isRecordingVideo {
            recordingCoordinator.stopRecording { [weak self] in
                self?.isRecordingVideo = false
            }
        } else {
            isRecordingVideo = true
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            recordingCoordinator.startRecording(resolution: selectedResolution)
        }
    }

    private func capturePhotoNow() {
        guard !isCapturing else { return }
        isCapturing = true
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()

        let currentFlash = flashMode
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let settings = AVCapturePhotoSettings()
            if self.photoOutput.supportedFlashModes.contains(currentFlash) {
                settings.flashMode = currentFlash
            }
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }
}

// MARK: - Fotoğraf Kayıt Delegesi

extension CameraManager: AVCapturePhotoCaptureDelegate {
    nonisolated func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        Task { @MainActor in
            self.isCapturing = false
        }

        guard error == nil,
              let data = photo.fileDataRepresentation(),
              let image = UIImage(data: data) else {
            return
        }

        Task { @MainActor in
            self.lastCapturedImage = image
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
        }
    }
}
