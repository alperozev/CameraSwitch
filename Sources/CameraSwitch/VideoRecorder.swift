
import Foundation
import AVFoundation
import Combine
import CoreMedia
import CoreVideo
import AudioToolbox
import Photos

final class VideoRecorder: NSObject,
    ObservableObject,
    AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureAudioDataOutputSampleBufferDelegate {

    @Published private(set) var isRecording = false
    @Published private(set) var recordedURL: URL?
    @Published private(set) var photoSaveMessage: String?
    @Published var errorMessage: String?

    let writerQueue = DispatchQueue(
        label: "CameraSwitch.VideoWriterQueue"
    )

    // These properties are accessed only on writerQueue.
    private var recordingRequested = false
    private var isFinishing = false

    private var assetWriter: AVAssetWriter?
    private var videoWriterInput: AVAssetWriterInput?
    private var audioWriterInput: AVAssetWriterInput?

    private var recordingURL: URL?
    private var pendingAudioSamples: [CMSampleBuffer] = []

    private var videoWidth = 0
    private var videoHeight = 0

    // MARK: - Start Recording

    func startRecording() {

        writerQueue.async { [weak self] in

            guard let self = self else { return }
            guard !self.recordingRequested else { return }

            do {
                let url = try self.makeRecordingURL()

                self.clearWriterState()
                self.recordingURL = url
                self.recordingRequested = true

                DispatchQueue.main.async {
                    self.isRecording = true
                    self.recordedURL = nil
                    self.errorMessage = nil
                    self.photoSaveMessage = nil
                }

            } catch {
                self.publishError(error.localizedDescription)
            }
        }
    }

    // MARK: - Stop Recording

func stopRecording(completion: (() -> Void)? = nil) {

    writerQueue.async { [weak self] in

        guard let self = self else { return }

        guard self.recordingRequested else {
            DispatchQueue.main.async {
                completion?()
            }
            return
        }

        self.recordingRequested = false

        guard let writer = self.assetWriter,
              let audioInput = self.audioWriterInput,
              let videoInput = self.videoWriterInput else {

            self.clearWriterState()

            DispatchQueue.main.async {
                self.isRecording = false
                self.errorMessage =
                    "Kayıt başlatılamadı. Kameradan görüntü alınamadı."
                completion?()
            }
            return
        }

        guard writer.status == .writing else {

            let message = writer.error?.localizedDescription
                ?? "Video yazıcısı çalışır durumda değil."

            self.clearWriterState()

            DispatchQueue.main.async {
                self.isRecording = false
                self.errorMessage = message
                completion?()
            }
            return
        }

        let finishedURL = self.recordingURL

        audioInput.requestMediaDataWhenReady(on: self.writerQueue) {

            [weak self] in

            guard let self = self else { return }

            guard self.assetWriter === writer,
      writer.status == .writing else {

    if self.assetWriter === writer {
        let message = writer.error?.localizedDescription
            ?? "Video yazıcısı beklenmedik şekilde durdu."

        self.clearWriterState()
        self.publishError(message)
    }

    DispatchQueue.main.async {
        completion?()
    }

    return
}

            self.drainPendingAudioSamples()

            guard self.assetWriter === writer,
      writer.status == .writing else {

    if self.assetWriter === writer {
        let message = writer.error?.localizedDescription
            ?? "Video yazıcısı beklenmedik şekilde durdu."

        self.clearWriterState()
        self.publishError(message)
    }

    DispatchQueue.main.async {
        completion?()
    }

    return
}

            guard self.pendingAudioSamples.isEmpty else {
                return
            }

            guard !self.isFinishing else {
                return
            }

            self.isFinishing = true

            audioInput.markAsFinished()
            videoInput.markAsFinished()

            writer.finishWriting {

                let success = writer.status == .completed
                let writerError = writer.error

                self.writerQueue.async {

                    self.clearWriterState()

                    DispatchQueue.main.async {

                        self.isRecording = false

                        if success, let url = finishedURL {

                            self.recordedURL = url
                            self.saveToPhotos(url)

                        } else {

                            self.errorMessage =
                                writerError?.localizedDescription
                                ?? "Video dosyası tamamlanamadı."
                        }

                        completion?()
                    }
                }
            }
        }
    }
}


// MARK: - Synchronized Sample Processing

func processSynchronizedVideoSample(_ sampleBuffer: CMSampleBuffer) {
    guard CMSampleBufferDataIsReady(sampleBuffer) else {
        return
    }

    appendVideoSample(sampleBuffer)
}

func processSynchronizedAudioSample(_ sampleBuffer: CMSampleBuffer) {
    guard CMSampleBufferDataIsReady(sampleBuffer) else {
        return
    }

    appendAudioSample(sampleBuffer)
}

    // MARK: - Capture Output Delegate

    func captureOutput(
    _ output: AVCaptureOutput,
    didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
) {

    guard CMSampleBufferDataIsReady(sampleBuffer) else {
        return
    }

    if output is AVCaptureVideoDataOutput {

        appendVideoSample(sampleBuffer)

    } else if output is AVCaptureAudioDataOutput {

        appendAudioSample(sampleBuffer)
    }
}

    // MARK: - Video Samples

    private func appendVideoSample(_ sampleBuffer: CMSampleBuffer) {

        guard recordingRequested else { return }

        if assetWriter == nil {
            guard createWriter(firstVideoSample: sampleBuffer) else {
                return
            }
        }

        guard let writer = assetWriter,
              let input = videoWriterInput,
              writer.status == .writing else {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            failRecording("Video görüntüsü okunamadı.")
            return
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        // Both cameras must deliver the same frame dimensions.
        guard width == videoWidth && height == videoHeight else {
            failRecording(
                "Kamera değişiminde görüntü boyutu değişti. "
                + "Kayıt güvenli biçimde durduruldu."
            )
            return
        }

        guard input.isReadyForMoreMediaData else {
            return
        }

        if !input.append(sampleBuffer) {
            failRecording(
                writer.error?.localizedDescription
                ?? "Video verisi dosyaya yazılamadı."
            )
        }
    }

    // MARK: - Audio Samples

private func appendAudioSample(_ sampleBuffer: CMSampleBuffer) {

    guard recordingRequested else { return }

    guard pendingAudioSamples.count < 150 else {
        failRecording(
            "Ses verisi kayıt sisteminin işleme hızını aştı."
        )
        return
    }

    pendingAudioSamples.append(sampleBuffer)

    drainPendingAudioSamples()
}

// MARK: - Drain Audio Queue

private func drainPendingAudioSamples() {

    guard let writer = assetWriter,
          writer.status == .writing,
          let input = audioWriterInput else {
        return
    }

    while input.isReadyForMoreMediaData &&
          !pendingAudioSamples.isEmpty {

        let sampleBuffer = pendingAudioSamples.removeFirst()

        if !input.append(sampleBuffer) {

            failRecording(
                writer.error?.localizedDescription
                ?? "Ses verisi dosyaya yazılamadı."
            )

            return
        }
    }
}

    // MARK: - Create Writer

    private func createWriter(
        firstVideoSample: CMSampleBuffer
    ) -> Bool {

        guard let pixelBuffer =
            CMSampleBufferGetImageBuffer(firstVideoSample) else {

            failRecording("İlk video karesi okunamadı.")
            return false
        }

        guard let url = recordingURL else {
            failRecording("Kayıt dosyasının konumu oluşturulamadı.")
            return false
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        do {

            let writer = try AVAssetWriter(
                outputURL: url,
                fileType: .mov
            )

           let videoSettings: [String: Any] = [
    AVVideoCodecKey: AVVideoCodecType.h264,
    AVVideoWidthKey: width,
    AVVideoHeightKey: height,
    AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: 45_000_000,
        AVVideoExpectedSourceFrameRateKey: 60,
        AVVideoMaxKeyFrameIntervalKey: 60
    ]
]

            let videoInput = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: videoSettings
            )

            videoInput.expectsMediaDataInRealTime = true

            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 128_000
            ]

            let audioInput = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: audioSettings
            )

            audioInput.expectsMediaDataInRealTime = true

            guard writer.canAdd(videoInput),
                  writer.canAdd(audioInput) else {

                failRecording("Video veya ses kanalı oluşturulamadı.")
                return false
            }

            writer.add(videoInput)
            writer.add(audioInput)

            writer.shouldOptimizeForNetworkUse = true

            guard writer.startWriting() else {

                failRecording(
                    writer.error?.localizedDescription
                    ?? "Video yazıcısı başlatılamadı."
                )
                return false
            }

            // Start the file at the earliest available audio/video timestamp.
            var startTime =
                CMSampleBufferGetPresentationTimeStamp(firstVideoSample)

            for audioSample in pendingAudioSamples {

                let audioTime =
                    CMSampleBufferGetPresentationTimeStamp(audioSample)

                if CMTimeCompare(audioTime, startTime) < 0 {
                    startTime = audioTime
                }
            }

            writer.startSession(atSourceTime: startTime)

            self.assetWriter = writer
            self.videoWriterInput = videoInput
            self.audioWriterInput = audioInput

            self.videoWidth = width
            self.videoHeight = height

            // Write buffered audio samples first.
        drainPendingAudioSamples()

            return true

        } catch {

            failRecording(error.localizedDescription)
            return false
        }
    }

private func saveToPhotos(_ url: URL) {

    PHPhotoLibrary.requestAuthorization(for: .addOnly) {
        [weak self] status in

        guard let self = self else { return }

        guard status == .authorized || status == .limited else {
            DispatchQueue.main.async {
                self.photoSaveMessage =
                    "Fotoğraflar izni verilmedi. Video uygulamada kaldı."
            }
            return
        }

        PHPhotoLibrary.shared().performChanges({

            PHAssetChangeRequest.creationRequestForAssetFromVideo(
                atFileURL: url
            )

        }) { success, error in

            DispatchQueue.main.async {

                self.photoSaveMessage = success
                    ? "Video Fotoğraflar'a kaydedildi."
                    : (error?.localizedDescription
                       ?? "Fotoğraflar'a kaydedilemedi.")
            }
        }
    }
}

    // MARK: - File Location

    private func makeRecordingURL() throws -> URL {

        let documents = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        )[0]

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"

        let filename =
            "CameraSwitch_\(formatter.string(from: Date()))_\(UUID().uuidString.prefix(6)).mov"

        return documents.appendingPathComponent(filename)
    }

    // MARK: - Error Handling

    private func failRecording(_ message: String) {

        recordingRequested = false

        assetWriter?.cancelWriting()

        clearWriterState()

        publishError(message)
    }

    private func publishError(_ message: String) {

        DispatchQueue.main.async { [weak self] in
            self?.isRecording = false
            self?.errorMessage = message
        }
    }

    func clearError() {
        errorMessage = nil
    }

    private func clearWriterState() {
isFinishing = false

        assetWriter = nil
        videoWriterInput = nil
        audioWriterInput = nil

        recordingURL = nil
        pendingAudioSamples.removeAll()

        videoWidth = 0
        videoHeight = 0
    }
}
