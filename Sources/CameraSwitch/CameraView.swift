
import SwiftUI
import AVFoundation
import UIKit

struct CameraView: View {

    @StateObject private var cameraManager = CameraManager()

    private var formattedRecordingDuration: String {
        let totalSeconds = max(0, Int(cameraManager.videoRecorder.elapsedRecordingTime))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    var body: some View {

        ZStack {

            Color.black.ignoresSafeArea()

            CameraPreview(
                session: cameraManager.session,
                isFrontCamera: cameraManager.currentPosition == .front,
                zoomFactor: cameraManager.zoomFactor,
                onFocusTap: { point in
                    cameraManager.focus(at: point)
                },
                onZoom: { factor in
                    cameraManager.setZoom(factor)
                },
                onExposureBias: { bias in
                    cameraManager.setExposureBias(bias)
                }
            )
                .ignoresSafeArea()

            VStack {

                Spacer()

                VStack(spacing: 16) {

                    HStack {

                        Text(
                            cameraManager.currentPosition == .back
                            ? "Arka Kamera"
                            : "Ön Kamera"
                        )
                        .font(.headline)
                        .foregroundColor(.white)

                        if cameraManager.zoomFactor > 1.05 {
                            Text(String(format: "%.1fx", Double(cameraManager.zoomFactor)))
                                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                                .foregroundColor(.yellow)
                        }

                        Spacer()

                        Button {
                            cameraManager.switchCamera()
                        } label: {

                            Label(
                                "Kamera Değiştir",
                                systemImage: "arrow.triangle.2.circlepath"
                            )
                            .font(.subheadline.bold())
                            .foregroundColor(.white)
                            .padding()
                            .background(.ultraThinMaterial)
                            .clipShape(Capsule())
                        }
                        .disabled(!cameraManager.isRunning)
                    }

                    HStack(spacing: 12) {
                        Button {

                            if cameraManager.videoRecorder.isRecording {
                                cameraManager.videoRecorder.stopRecording()
                            } else {
                                cameraManager.videoRecorder.startRecording()
                            }

                        } label: {

                        HStack {

                            Image(
                                systemName:
                                    cameraManager.videoRecorder.isRecording
                                    ? "stop.circle.fill"
                                    : "record.circle"
                            )
                            .font(.title2)

                            Text(
                                cameraManager.videoRecorder.isRecording
                                ? "Kaydı Durdur"
                                : "Kaydı Başlat"
                            )
                            .font(.headline)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(
                            cameraManager.videoRecorder.isRecording
                            ? Color.red
                            : Color.green
                        )
                        .clipShape(Capsule())
                        }
                        .disabled(!cameraManager.isRunning)

                        if cameraManager.videoRecorder.isRecording {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Color.red)
                                    .frame(width: 8, height: 8)

                                Text(formattedRecordingDuration)
                                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                                    .foregroundColor(.white)
                                    .monospacedDigit()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial)
                            .clipShape(Capsule())
                            .accessibilityLabel("Kayıt süresi " + formattedRecordingDuration)
                        }
                    }

                
if let url = cameraManager.videoRecorder.recordedURL {

    Text("Kaydedildi: \(url.lastPathComponent)")
        .font(.caption)
        .foregroundColor(.white)
        .lineLimit(1)
}

if let message = cameraManager.videoRecorder.photoSaveMessage {

    Text(message)
        .font(.caption)
        .foregroundColor(.white)
        .multilineTextAlignment(.center)
}

                }
                .padding()
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .padding()
            }
        }

        .onAppear {
            cameraManager.requestPermissionAndConfigure()
        }

        .onDisappear {
            cameraManager.stopSession()
        }

        .alert(
            "CameraSwitch",
            isPresented: Binding(
                get: {
                    cameraManager.errorMessage != nil
                    || cameraManager.videoRecorder.errorMessage != nil
                },
                set: { isPresented in
                    if !isPresented {
                        cameraManager.errorMessage = nil
                        cameraManager.videoRecorder.clearError()
                    }
                }
            )
        ) {

            Button("Tamam", role: .cancel) {
                cameraManager.errorMessage = nil
                cameraManager.videoRecorder.clearError()
            }

        } message: {

            Text(
                cameraManager.errorMessage
                ?? cameraManager.videoRecorder.errorMessage
                ?? "Bilinmeyen hata"
            )
        }
    }
}

// MARK: - Camera Preview


struct CameraPreview: UIViewRepresentable {

    let session: AVCaptureSession
    let isFrontCamera: Bool
    let zoomFactor: CGFloat
    let onFocusTap: (CGPoint) -> Void
    let onZoom: (CGFloat) -> Void
    let onExposureBias: (Float) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onFocusTap: onFocusTap,
            onZoom: onZoom,
            onExposureBias: onExposureBias
        )
    }

    func makeUIView(context: Context) -> PreviewView {
        let preview = PreviewView()
        preview.videoPreviewLayer.session = session
        preview.videoPreviewLayer.videoGravity = .resizeAspectFill

        let tapGesture = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        preview.addGestureRecognizer(tapGesture)

        let pinchGesture = UIPinchGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePinch(_:))
        )
        preview.addGestureRecognizer(pinchGesture)

        // One-finger vertical drag adjusts brightness while the focus
        // square is visible.
        let panGesture = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePan(_:))
        )
        panGesture.maximumNumberOfTouches = 1
        preview.addGestureRecognizer(panGesture)

        context.coordinator.previewView = preview
        updateMirroring(preview.videoPreviewLayer)

        return preview
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        if uiView.videoPreviewLayer.session !== session {
            uiView.videoPreviewLayer.session = session
        }

        context.coordinator.onFocusTap = onFocusTap
        context.coordinator.onZoom = onZoom
        context.coordinator.onExposureBias = onExposureBias
        context.coordinator.currentZoom = zoomFactor
        updateMirroring(uiView.videoPreviewLayer)
    }

    private func updateMirroring(
        _ layer: AVCaptureVideoPreviewLayer
    ) {
        guard let connection = layer.connection,
              connection.isVideoMirroringSupported else {
            return
        }

        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = isFrontCamera
    }

    final class Coordinator: NSObject {
        weak var previewView: PreviewView?
        var onFocusTap: (CGPoint) -> Void
        var onZoom: (CGFloat) -> Void
        var onExposureBias: (Float) -> Void
        var currentZoom: CGFloat = 1.0
        private var zoomAtPinchStart: CGFloat = 1.0
        private var biasAtPanStart: Float = 0

        init(
            onFocusTap: @escaping (CGPoint) -> Void,
            onZoom: @escaping (CGFloat) -> Void,
            onExposureBias: @escaping (Float) -> Void
        ) {
            self.onFocusTap = onFocusTap
            self.onZoom = onZoom
            self.onExposureBias = onExposureBias
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let previewView, previewView.isIndicatorActive else { return }

            switch gesture.state {
            case .began:
                biasAtPanStart = previewView.exposureBias
            case .changed:
                let translation = gesture.translation(in: previewView)
                let requested = biasAtPanStart
                    - Float(translation.y / PreviewView.pointsPerEV)
                let applied = previewView.setExposureBias(requested)
                onExposureBias(applied)
            default:
                break
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                zoomAtPinchStart = currentZoom
            case .changed:
                onZoom(zoomAtPinchStart * gesture.scale)
            default:
                break
            }
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let previewView else { return }

            let viewPoint = gesture.location(in: previewView)
            let devicePoint = previewView.videoPreviewLayer
                .captureDevicePointConverted(fromLayerPoint: viewPoint)

            previewView.showFocusIndicator(at: viewPoint)
            onFocusTap(devicePoint)
        }
    }
}


final class PreviewView: UIView {

    // Brightness slider geometry: 1 EV = 20 points of sun movement.
    static let pointsPerEV: CGFloat = 20
    static let maxBiasMagnitude: Float = 3
    private let indicatorVisibleDuration: TimeInterval = 3.0

    private let focusIndicatorLayer = CAShapeLayer()
    private let exposureTrackLayer = CAShapeLayer()
    private let sunImageView = UIImageView()
    private var focusIndicatorHideWorkItem: DispatchWorkItem?
    private var indicatorCenter = CGPoint.zero

    private(set) var isIndicatorActive = false
    private(set) var exposureBias: Float = 0

    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureFocusIndicator()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureFocusIndicator()
    }

    var videoPreviewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }

    func showFocusIndicator(at point: CGPoint) {
        let size: CGFloat = 72
        let rect = CGRect(
            x: point.x - size / 2,
            y: point.y - size / 2,
            width: size,
            height: size
        )

        indicatorCenter = point
        exposureBias = 0
        isIndicatorActive = true

        // Put the brightness slider on the right of the square, or on the
        // left when there is no room near the screen edge.
        let sideGap: CGFloat = 28
        let rightX = rect.maxX + sideGap
        let sliderX = rightX + 16 <= bounds.width ? rightX : rect.minX - sideGap

        let halfTrack = PreviewView.pointsPerEV * CGFloat(PreviewView.maxBiasMagnitude)
        let trackPath = UIBezierPath()
        trackPath.move(to: CGPoint(x: sliderX, y: point.y - halfTrack))
        trackPath.addLine(to: CGPoint(x: sliderX, y: point.y + halfTrack))

        focusIndicatorLayer.removeAnimation(forKey: "focusFade")
        exposureTrackLayer.removeAnimation(forKey: "focusFade")
        focusIndicatorLayer.path = UIBezierPath(
            roundedRect: rect,
            cornerRadius: 4
        ).cgPath
        exposureTrackLayer.path = trackPath.cgPath
        focusIndicatorLayer.opacity = 1
        exposureTrackLayer.opacity = 0.6

        sunImageView.layer.removeAllAnimations()
        sunImageView.center = CGPoint(x: sliderX, y: point.y)
        sunImageView.alpha = 1

        scheduleIndicatorHide()
    }

    // Moves the sun along the track and returns the bias actually used.
    func setExposureBias(_ requested: Float) -> Float {
        let limit = PreviewView.maxBiasMagnitude
        let bias = max(-limit, min(requested, limit))
        exposureBias = bias

        sunImageView.center = CGPoint(
            x: sunImageView.center.x,
            y: indicatorCenter.y - CGFloat(bias) * PreviewView.pointsPerEV
        )

        // Keep everything visible while the user is adjusting.
        focusIndicatorLayer.removeAnimation(forKey: "focusFade")
        exposureTrackLayer.removeAnimation(forKey: "focusFade")
        focusIndicatorLayer.opacity = 1
        exposureTrackLayer.opacity = 0.6
        sunImageView.layer.removeAllAnimations()
        sunImageView.alpha = 1
        scheduleIndicatorHide()

        return bias
    }

    private func scheduleIndicatorHide() {
        focusIndicatorHideWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }

            self.isIndicatorActive = false

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = 0.25
            self.focusIndicatorLayer.add(fade, forKey: "focusFade")
            self.exposureTrackLayer.add(fade, forKey: "focusFade")
            self.focusIndicatorLayer.opacity = 0
            self.exposureTrackLayer.opacity = 0

            UIView.animate(withDuration: 0.25) {
                self.sunImageView.alpha = 0
            }
        }

        focusIndicatorHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + indicatorVisibleDuration,
            execute: workItem
        )
    }

    private func configureFocusIndicator() {
        focusIndicatorLayer.fillColor = UIColor.clear.cgColor
        focusIndicatorLayer.strokeColor = UIColor.systemYellow.cgColor
        focusIndicatorLayer.lineWidth = 1.5
        focusIndicatorLayer.opacity = 0
        layer.addSublayer(focusIndicatorLayer)

        exposureTrackLayer.fillColor = UIColor.clear.cgColor
        exposureTrackLayer.strokeColor = UIColor.systemYellow.cgColor
        exposureTrackLayer.lineWidth = 1
        exposureTrackLayer.opacity = 0
        layer.addSublayer(exposureTrackLayer)

        let symbolConfig = UIImage.SymbolConfiguration(
            pointSize: 20,
            weight: .regular
        )
        sunImageView.image = UIImage(
            systemName: "sun.max.fill",
            withConfiguration: symbolConfig
        )
        sunImageView.tintColor = .systemYellow
        sunImageView.contentMode = .scaleAspectFit
        sunImageView.frame = CGRect(x: 0, y: 0, width: 26, height: 26)
        sunImageView.alpha = 0
        addSubview(sunImageView)
    }
}
