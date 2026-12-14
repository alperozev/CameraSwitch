import AVFoundation
import SwiftUI

struct ContentView: View {
    @StateObject private var camera = CameraManager()

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                CameraPreviewView(
                    session: camera.session,
                    position: camera.currentPosition,
                    isFrontMirrorEnabled: camera.isFrontMirrorEnabled,
                    connectionRevision: camera.connectionRevision
                ) { devicePoint, screenPoint in
                    camera.focusAndExpose(at: devicePoint, screenPoint: screenPoint)
                }
                .ignoresSafeArea()

                if camera.showFocusReticle, let point = camera.focusScreenPoint {
                    FocusReticleView(
                        position: point,
                        containerSize: geo.size,
                        exposureBias: $camera.exposureBias,
                        minBias: camera.minExposureBias,
                        maxBias: camera.maxExposureBias,
                        onBiasChanged: { newBias in
                            camera.updateExposureBias(newBias)
                        }
                    )
                }

                if let remaining = camera.countdownRemaining {
                    Text("\(remaining)")
                        .font(.system(size: 96, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.6), radius: 10)
                }

                VStack(spacing: 14) {
                    topControlsBar

                    if let status = camera.statusMessage {
                        Text(status)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.75))
                            .clipShape(Capsule())
                            .transition(.opacity)
                    }

                    Spacer()

                    if camera.isManualFocusEnabled {
                        manualFocusSlider
                    }

                    modeSelectorBar
                    bottomControlsBar
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)

                if let error = camera.permissionError {
                    Text(error)
                        .foregroundColor(.white)
                        .padding()
                        .background(Color.red.opacity(0.85))
                        .cornerRadius(12)
                }
            }
        }
    }

    // MARK: - Üst Kontrol Çubuğu

    private var topControlsBar: some View {
        HStack(spacing: 10) {
            // Flaş
            Button {
                cycleFlashMode()
            } label: {
                Image(systemName: flashIconName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(camera.flashMode == .on ? .yellow : .white)
                    .frame(width: 38, height: 38)
                    .background(Color.black.opacity(0.45))
                    .clipShape(Circle())
            }

            Spacer()

            // Fotoğraf Modunda Süre Sayacı / Video Modunda Çözünürlük & FPS Seçici
            if camera.captureMode == .photo {
                HStack(spacing: 4) {
                    Image(systemName: "timer")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(camera.timerOption == .off ? .white : .yellow)

                    ForEach(TimerOption.allCases) { option in
                        Button {
                            camera.timerOption = option
                        } label: {
                            Text(option.label)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(camera.timerOption == option ? .black : .white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(camera.timerOption == option ? Color.yellow : Color.clear)
                                .clipShape(Capsule())
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.black.opacity(0.45))
                .clipShape(Capsule())
            } else {
                HStack(spacing: 6) {
                    Button {
                        camera.toggleResolution()
                    } label: {
                        Text(camera.selectedResolution.rawValue)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(camera.isRecordingVideo ? .white.opacity(0.6) : .yellow)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    .disabled(camera.isRecordingVideo)

                    Text("·")
                        .foregroundColor(.white.opacity(0.5))

                    Button {
                        camera.toggleFrameRate()
                    } label: {
                        Text("\(camera.selectedFrameRate.label) FPS")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(camera.isRecordingVideo ? .white.opacity(0.6) : .yellow)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    .disabled(camera.isRecordingVideo)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.black.opacity(0.45))
                .clipShape(Capsule())
            }

            Spacer()

            // Ön Kamera Ayna Aç/Kapat
            Button {
                camera.toggleFrontMirror(!camera.isFrontMirrorEnabled)
            } label: {
                Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(camera.isFrontMirrorEnabled ? .black : .white)
                    .frame(width: 38, height: 38)
                    .background(camera.isFrontMirrorEnabled ? Color.yellow : Color.black.opacity(0.45))
                    .clipShape(Circle())
            }

            // Manuel Odak (MF / AF)
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    camera.setManualFocusEnabled(!camera.isManualFocusEnabled)
                }
            } label: {
                Text(camera.isManualFocusEnabled ? "MF" : "AF")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(camera.isManualFocusEnabled ? .black : .white)
                    .frame(width: 38, height: 38)
                    .background(camera.isManualFocusEnabled ? Color.yellow : Color.black.opacity(0.45))
                    .clipShape(Circle())
            }
        }
    }

    // MARK: - Manuel Lens Odağı Kaydırıcısı

    private var manualFocusSlider: some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: "camera.macro")
                    .foregroundColor(.yellow)
                Slider(
                    value: Binding(
                        get: { camera.lensPosition },
                        set: { camera.updateManualLensPosition($0) }
                    ),
                    in: 0.0...1.0
                )
                .tint(.yellow)
                Image(systemName: "mountain.2.fill")
                    .foregroundColor(.yellow)
            }
            Text("Manuel Odak: \(Int(camera.lensPosition * 100))%")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.85))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.55))
        .cornerRadius(14)
    }

    // MARK: - Fotoğraf / Video Mod Seçici

    private var modeSelectorBar: some View {
        HStack(spacing: 16) {
            ForEach(CaptureMode.allCases) { mode in
                Button {
                    guard !camera.isRecordingVideo else { return }
                    camera.cancelCountdown()
                    camera.captureMode = mode
                } label: {
                    Text(mode.rawValue)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(camera.captureMode == mode ? .yellow : .white.opacity(0.7))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(camera.captureMode == mode ? Color.black.opacity(0.5) : Color.clear)
                        .clipShape(Capsule())
                }
            }
        }
    }

    // MARK: - Alt Kontrol Çubuğu

    private var bottomControlsBar: some View {
        HStack {
            Group {
                if let image = camera.lastCapturedImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.white.opacity(0.15)
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.white.opacity(0.4), lineWidth: 1)
            )

            Spacer()

            Button {
                camera.triggerPrimaryAction()
            } label: {
                ZStack {
                    Circle()
                        .stroke(Color.white, lineWidth: 4)
                        .frame(width: 74, height: 74)

                    if camera.countdownRemaining != nil || camera.isRecordingVideo {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.red)
                            .frame(width: 30, height: 30)
                    } else {
                        Circle()
                            .fill(camera.captureMode == .video ? Color.red : Color.white)
                            .frame(width: 62, height: 62)
                    }
                }
            }

            Spacer()

            Button {
                camera.switchCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 52, height: 52)
                    .background(Color.white.opacity(0.18))
                    .clipShape(Circle())
            }
        }
    }

    private var flashIconName: String {
        switch camera.flashMode {
        case .off: return "bolt.slash.fill"
        case .on: return "bolt.fill"
        case .auto: return "bolt.badge.a.fill"
        @unknown default: return "bolt.slash.fill"
        }
    }

    private func cycleFlashMode() {
        switch camera.flashMode {
        case .off: camera.flashMode = .on
        case .on: camera.flashMode = .auto
        case .auto: camera.flashMode = .off
        @unknown default: camera.flashMode = .off
        }
    }
}
