
import Foundation
import AVFoundation
import Combine
import CoreVideo
import CoreMedia

final class CameraManager: NSObject,
                           ObservableObject,
                           AVCaptureVideoDataOutputSampleBufferDelegate,
                           AVCaptureAudioDataOutputSampleBufferDelegate {

    let session = AVCaptureSession()
    let videoRecorder = VideoRecorder()

    private let audioManager = AudioManager()

    private let sessionQueue = DispatchQueue(
        label: "CameraSwitch.SessionQueue"
    )


    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()

    private var currentVideoInput: AVCaptureDeviceInput?
    private var currentAudioInput: AVCaptureDeviceInput?

    private var backCameraDevice: AVCaptureDevice?
    private var frontCameraDevice: AVCaptureDevice?

    private var backCameraFormat: AVCaptureDevice.Format?
    private var frontCameraFormat: AVCaptureDevice.Format?

    private let targetWidth: Int32 = 3840
    private let targetHeight: Int32 = 2160
    private let targetFPS: Int32 = 60

    private var isConfigured = false
    private var cancellables = Set<AnyCancellable>()

    @Published private(set) var isRunning = false
    @Published private(set) var currentPosition: AVCaptureDevice.Position = .back
    @Published private(set) var zoomFactor: CGFloat = 1.0

    // Upper limit for pinch zoom (also limited by the active format).
    private let maxAllowedZoom: CGFloat = 10.0
    @Published var errorMessage: String?

    // MARK: - Initialization

    override init() {
        super.init()

        videoRecorder.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    // MARK: - Permissions

    func requestPermissionAndConfigure() {

        switch AVCaptureDevice.authorizationStatus(for: .video) {

        case .authorized:
            requestMicrophonePermissionAndConfigure()

        case .notDetermined:

            AVCaptureDevice.requestAccess(for: .video) {
                [weak self] granted in

                guard let self = self else { return }

                if granted {
                    self.requestMicrophonePermissionAndConfigure()
                } else {
                    self.publishError("Kamera izni verilmedi.")
                }
            }

        case .denied, .restricted:
            publishError(
                "Kamera erişimi ayarlardan etkinleştirilmelidir."
            )

        @unknown default:
            publishError("Kamera izni kontrol edilemedi.")
        }
    }

    private func requestMicrophonePermissionAndConfigure() {

        audioManager.requestPermission { [weak self] granted in

            guard let self = self else { return }

            if granted {
                self.configureSession()
            } else {
                self.publishError("Mikrofon izni verilmedi.")
            }
        }
    }

    // MARK: - Configure Session

    private func configureSession() {

        sessionQueue.async { [weak self] in

            guard let self = self else { return }

            if self.isConfigured {

                if !self.session.isRunning {
                    self.session.startRunning()

                    DispatchQueue.main.async {
                        self.isRunning = self.session.isRunning
                    }
                }

                return
            }

            guard let backCamera = self.findCamera(position: .back),
                  let frontCamera = self.findCamera(position: .front) else {

                self.publishError("Ön veya arka kamera bulunamadı.")
                return
            }

            guard let backFormat = self.find4K60Format(for: backCamera),
                  let frontFormat = self.find4K60Format(for: frontCamera) else {

                self.publishError(
                    "Her iki kamerada ortak 4K 60 FPS formatı bulunamadı."
                )
                return
            }

            do {

                self.session.automaticallyConfiguresApplicationAudioSession = false
                try self.audioManager.configureAudioSession()

                guard let microphone =
                    AVCaptureDevice.default(for: .audio) else {

                    self.publishError("Mikrofon bulunamadı.")
                    return
                }

                let cameraInput = try AVCaptureDeviceInput(
                    device: backCamera
                )

                let microphoneInput = try AVCaptureDeviceInput(
                    device: microphone
                )

                let pixelFormat =
                    kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

                self.videoOutput.alwaysDiscardsLateVideoFrames = true

                self.videoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String:
                        Int(pixelFormat)
                ]

                self.session.beginConfiguration()

                self.session.sessionPreset = .inputPriority

                try self.configureCaptureDevice(
                    backCamera,
                    format: backFormat
                )

                guard self.session.canAddInput(cameraInput) else {
                    self.session.commitConfiguration()
                    self.publishError("Arka kamera oturuma eklenemedi.")
                    return
                }

                self.session.addInput(cameraInput)

                guard self.session.canAddInput(microphoneInput) else {
                    self.session.removeInput(cameraInput)
                    self.session.commitConfiguration()
                    self.publishError("Mikrofon oturuma eklenemedi.")
                    return
                }

                self.session.addInput(microphoneInput)

                guard self.session.canAddOutput(self.videoOutput) else {
                    self.session.removeInput(microphoneInput)
                    self.session.removeInput(cameraInput)
                    self.session.commitConfiguration()
                    self.publishError("Video çıkışı oluşturulamadı.")
                    return
                }

                self.session.addOutput(self.videoOutput)

                guard self.session.canAddOutput(self.audioOutput) else {
                    self.session.removeOutput(self.videoOutput)
                    self.session.removeInput(microphoneInput)
                    self.session.removeInput(cameraInput)
                    self.session.commitConfiguration()
                    self.publishError("Ses çıkışı oluşturulamadı.")
                    return
                }

                self.session.addOutput(self.audioOutput)

                // Audio and video are delivered independently, so audio keeps
                // flowing without gaps while the video stalls during a camera
                // switch. Both use the same capture clock, so the original
                // timestamps keep them in sync. Same serial queue for both.
                self.videoOutput.setSampleBufferDelegate(
                    self,
                    queue: self.videoRecorder.writerQueue
                )
                self.audioOutput.setSampleBufferDelegate(
                    self,
                    queue: self.videoRecorder.writerQueue
                )

                self.configureVideoOutputRotation()
                self.updateVideoOutputMirroring(for: .back)

                self.session.commitConfiguration()

                self.currentVideoInput = cameraInput
                self.currentAudioInput = microphoneInput

                self.backCameraDevice = backCamera
                self.frontCameraDevice = frontCamera

                self.backCameraFormat = backFormat
                self.frontCameraFormat = frontFormat

                self.isConfigured = true

                self.session.startRunning()

                DispatchQueue.main.async {
                    self.isRunning = self.session.isRunning
                    self.currentPosition = .back
                }

            } catch {

                self.publishError(error.localizedDescription)
            }
        }
    }

    // MARK: - Find 4K 60 FPS Format

    private func find4K60Format(
        for device: AVCaptureDevice
    ) -> AVCaptureDevice.Format? {

        return device.formats.first { format in

            let dimensions = CMVideoFormatDescriptionGetDimensions(
                format.formatDescription
            )

            let hasCorrectResolution =
                dimensions.width == targetWidth &&
                dimensions.height == targetHeight

            let supports60FPS =
                format.videoSupportedFrameRateRanges.contains {
                    $0.minFrameRate <= Double(targetFPS) &&
                    $0.maxFrameRate >= Double(targetFPS)
                }

            return hasCorrectResolution && supports60FPS
        }
    }

    // MARK: - Apply Camera Format

    private func configureCaptureDevice(
        _ device: AVCaptureDevice,
        format: AVCaptureDevice.Format
    ) throws {

        try device.lockForConfiguration()

        defer {
            device.unlockForConfiguration()
        }

        device.activeFormat = format
        device.videoZoomFactor = 1.0
        device.setExposureTargetBias(0, completionHandler: nil)

        let frameDuration = CMTime(
            value: 1,
            timescale: targetFPS
        )

        device.activeVideoMinFrameDuration = frameDuration
        device.activeVideoMaxFrameDuration = frameDuration

        if device.isFocusModeSupported(.continuousAutoFocus) {
            device.focusMode = .continuousAutoFocus
        }

        if device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
        }
    }

    // MARK: - Tap to Focus and Expose

    func focus(at point: CGPoint) {
        sessionQueue.async { [weak self] in
            guard let self = self,
                  let device = self.currentVideoInput?.device else {
                return
            }

            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = point

                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    } else if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    }
                }

                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = point

                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    } else if device.isExposureModeSupported(.autoExpose) {
                        device.exposureMode = .autoExpose
                    }
                }

                // A new focus point starts with neutral brightness.
                device.setExposureTargetBias(0, completionHandler: nil)
            } catch {
                self.publishError("Odaklama yapılamadı: " + error.localizedDescription)
            }
        }
    }

    // MARK: - Manual Brightness (Exposure Compensation)

    func setExposureBias(_ bias: Float) {
        sessionQueue.async { [weak self] in
            guard let self = self,
                  let device = self.currentVideoInput?.device else {
                return
            }

            let clamped = max(
                device.minExposureTargetBias,
                min(bias, device.maxExposureTargetBias)
            )

            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(clamped, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                self.publishError("Parlaklık ayarlanamadı: " + error.localizedDescription)
            }
        }
    }

    // MARK: - Zoom

    func setZoom(_ factor: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self = self,
                  let device = self.currentVideoInput?.device else {
                return
            }

            let maxZoom = min(
                device.activeFormat.videoMaxZoomFactor,
                self.maxAllowedZoom
            )
            let clamped = max(1.0, min(factor, maxZoom))

            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = clamped
                device.unlockForConfiguration()
            } catch {
                self.publishError("Yakınlaştırma yapılamadı: " + error.localizedDescription)
                return
            }

            DispatchQueue.main.async {
                self.zoomFactor = clamped
            }
        }
    }

    // MARK: - Switch Camera

    func switchCamera() {

        sessionQueue.async { [weak self] in

            guard let self = self else { return }
            guard self.isConfigured else { return }

            guard let currentInput = self.currentVideoInput else {
                return
            }

            let newPosition: AVCaptureDevice.Position =
                currentInput.device.position == .back ? .front : .back

            let newCamera =
                newPosition == .front
                ? self.frontCameraDevice
                : self.backCameraDevice

            let newFormat =
                newPosition == .front
                ? self.frontCameraFormat
                : self.backCameraFormat

            guard let camera = newCamera,
                  let format = newFormat else {

                self.publishError("Diğer kameranın formatı bulunamadı.")
                return
            }

            do {

                let newInput = try AVCaptureDeviceInput(
                    device: camera
                )

                self.session.beginConfiguration()

                do {
                    try self.configureCaptureDevice(
                        camera,
                        format: format
                    )
                } catch {
                    self.session.commitConfiguration()
                    self.publishError(error.localizedDescription)
                    return
                }

                self.session.removeInput(currentInput)

                if self.session.canAddInput(newInput) {

                    self.session.addInput(newInput)
                    self.currentVideoInput = newInput

                    self.configureVideoOutputRotation()
                    self.updateVideoOutputMirroring(for: newPosition)

                    self.session.commitConfiguration()

                    DispatchQueue.main.async {
                        self.currentPosition = newPosition
                        self.zoomFactor = 1.0
                    }

                } else {

                    if self.session.canAddInput(currentInput) {
                        self.session.addInput(currentInput)
                    }

                    self.session.commitConfiguration()

                    self.publishError("Kamera değiştirilemedi.")
                }

            } catch {

                self.publishError(error.localizedDescription)
            }
        }
    }

    // MARK: - Video Rotation

    private func configureVideoOutputRotation() {

        guard let connection =
            videoOutput.connection(with: .video) else {
            return
        }

        if #available(iOS 17.0, *) {

            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }

        } else if connection.isVideoOrientationSupported {

            connection.videoOrientation = .portrait
        }
    }

    // MARK: - Video Mirroring

private func updateVideoOutputMirroring(
    for position: AVCaptureDevice.Position
) {

    guard let connection =
        videoOutput.connection(with: .video),
        connection.isVideoMirroringSupported else {
        return
    }

    connection.automaticallyAdjustsVideoMirroring = false

    connection.isVideoMirrored = (position == .front)
}
    // MARK: - Find Camera

    private func findCamera(
        position: AVCaptureDevice.Position
    ) -> AVCaptureDevice? {

        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [
                .builtInWideAngleCamera,
                .builtInTrueDepthCamera
            ],
            mediaType: .video,
            position: position
        )

        return discovery.devices.first
    }

    // MARK: - Stop Session

    func stopSession() {

        videoRecorder.stopRecording { [weak self] in

            guard let self = self else { return }

            self.sessionQueue.async {

                if self.session.isRunning {
                    self.session.stopRunning()
                }

                DispatchQueue.main.async {
                    self.isRunning = false
                }
            }
        }
    }

    // MARK: - Audio/Video Sample Delivery

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === videoOutput {
            videoRecorder.processSynchronizedVideoSample(sampleBuffer)
        } else if output === audioOutput {
            videoRecorder.processSynchronizedAudioSample(sampleBuffer)
        }
    }

    // MARK: - Error Handling

    private func publishError(_ message: String) {

        DispatchQueue.main.async { [weak self] in
            self?.errorMessage = message
        }
    }
}
