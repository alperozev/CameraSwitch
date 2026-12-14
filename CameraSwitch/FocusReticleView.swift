import SwiftUI

struct FocusReticleView: View {
    let position: CGPoint
    let containerSize: CGSize
    @Binding var exposureBias: Float
    let minBias: Float
    let maxBias: Float
    let onBiasChanged: (Float) -> Void

    @State private var dragStartBias: Float?

    var body: some View {
        HStack(spacing: 12) {
            Rectangle()
                .stroke(Color.yellow, lineWidth: 1.5)
                .frame(width: 74, height: 74)
                .overlay(
                    ZStack {
                        VStack {
                            Rectangle().fill(Color.yellow).frame(width: 1.5, height: 6)
                            Spacer()
                            Rectangle().fill(Color.yellow).frame(width: 1.5, height: 6)
                        }
                        HStack {
                            Rectangle().fill(Color.yellow).frame(width: 6, height: 1.5)
                            Spacer()
                            Rectangle().fill(Color.yellow).frame(width: 6, height: 1.5)
                        }
                    }
                )

            VStack(spacing: 4) {
                GeometryReader { geo in
                    let height = geo.size.height
                    let normalized = CGFloat((exposureBias - minBias) / max(maxBias - minBias, 0.01))
                    let yPos = height * (1.0 - normalized)

                    ZStack {
                        Rectangle()
                            .fill(Color.yellow.opacity(0.45))
                            .frame(width: 1.5, height: height)

                        Image(systemName: "sun.max.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.yellow)
                            .background(Color.black.opacity(0.35).clipShape(Circle()))
                            .position(x: geo.size.width / 2, y: yPos)
                    }
                }
                .frame(width: 24, height: 110)

                Text(String(format: "%+.1f", exposureBias))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.yellow)
            }
        }
        .position(x: clampedX(position.x), y: clampedY(position.y))
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    if dragStartBias == nil {
                        dragStartBias = exposureBias
                    }
                    let base = dragStartBias ?? exposureBias
                    let delta = Float(-value.translation.height / 140.0) * (maxBias - minBias)
                    onBiasChanged(base + delta)
                }
                .onEnded { _ in
                    dragStartBias = nil
                }
        )
    }

    private func clampedX(_ x: CGFloat) -> CGFloat {
        min(max(x, 55), max(containerSize.width - 75, 60))
    }

    private func clampedY(_ y: CGFloat) -> CGFloat {
        min(max(y, 120), max(containerSize.height - 180, 140))
    }
}
