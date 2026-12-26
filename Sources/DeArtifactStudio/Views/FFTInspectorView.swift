import CoreGraphics
import DeArtifactCore
import SwiftUI

/// Live 2D FFT Log-Magnitude Frequency Spectrum Inspector with detected checkerboard/harmonic peak overlays.
public struct FFTInspectorView: View {
    @ObservedObject var viewModel: StudioViewModel
    @State private var fftSplit: CGFloat = 0.5

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack {
                Label("2D FFT 주파수 스펙트럼 인스펙터", systemImage: "waveform.and.magnifyingglass")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Picker("", selection: $viewModel.fftSpectrumMode) {
                    ForEach(FFTSpectrumMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 220)

                Toggle("피크 표시", isOn: $viewModel.showFFTPeakMarkers)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.system(size: 11))

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        viewModel.showFFTInspector = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            if let fft = viewModel.fftInspection {
                HStack(alignment: .top, spacing: 16) {
                    // Spectrum Square Display
                    spectrumCanvas(fft: fft)
                        .frame(width: 208, height: 208)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                        )

                    // Diagnostics & Metrics
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            metricCard(
                                title: "검출 피크 · 전 → 후",
                                value: "\(fft.detectedPeaks.count) → \(fft.peaksAfter.count)개",
                                subtitle: "고조파 \(fft.detectedPeaks.filter(\.isHarmonicGrid).count) → \(fft.peaksAfter.filter(\.isHarmonicGrid).count)개",
                                color: fft.peaksAfter.isEmpty ? .green : .purple
                            )

                            metricCard(
                                title: "FFT 해상도",
                                value: "\(fft.fftSize)×\(fft.fftSize)",
                                subtitle: String(format: "연산: %.1f ms", viewModel.timings.checkerboardMs),
                                color: .cyan
                            )
                        }

                        // Checkerboard Severity Before -> After Gauge
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("체커보드 / 주기적 아티팩트 지수")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(String(format: "평균 감쇠 %.1f dB", fft.attenuationDB))
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.cyan)
                                    .help("원본 피크 위치의 평균 진폭 감쇠량입니다. 피크 수가 같아도 강도는 줄어들 수 있습니다.")
                            }

                            severityBar(label: "Before", value: fft.severityBefore, color: .orange)
                            severityBar(label: "After ", value: fft.severityAfter, color: .cyan)
                        }
                        .padding(10)
                        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

                        Text("중앙(DC)은 자연스러운 저주파 형태이며, 외곽·모서리의 밝은 점(빨간 표적)이 업샘플러·VAE의 체커보드(2×2 / 4×4) 주기 스파이크입니다.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack {
                    Spacer()
                    Text("이미지를 열면 실시간 2D FFT 주파수 스펙트럼과 체커보드 피크가 표시됩니다.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(height: 120)
            }
        }
        .padding(12)
        .background(Color(red: 0.11, green: 0.115, blue: 0.14))
        .overlay(alignment: .top) {
            Divider().background(Color.white.opacity(0.12))
        }
    }

    private func spectrumCanvas(fft: FFTInspectionData) -> some View {
        GeometryReader { geo in
            ZStack {
                switch viewModel.fftSpectrumMode {
                case .before:
                    Image(decorative: fft.beforeSpectrum, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                case .after:
                    Image(decorative: fft.afterSpectrum, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                case .split:
                    ZStack {
                        Image(decorative: fft.afterSpectrum, scale: 1.0)
                            .resizable()
                            .interpolation(.high)

                        Image(decorative: fft.beforeSpectrum, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .mask(alignment: .leading) {
                                Rectangle().frame(width: geo.size.width * fftSplit)
                            }

                        Rectangle()
                            .fill(Color.white.opacity(0.85))
                            .frame(width: 1.2)
                            .position(x: geo.size.width * fftSplit, y: geo.size.height / 2)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                fftSplit = min(max(v.location.x / max(1, geo.size.width), 0.05), 0.95)
                            }
                    )
                }

                // Subtle DC crosshair
                Path { path in
                    let midX = geo.size.width * 0.5
                    let midY = geo.size.height * 0.5
                    path.move(to: CGPoint(x: midX - 8, y: midY))
                    path.addLine(to: CGPoint(x: midX + 8, y: midY))
                    path.move(to: CGPoint(x: midX, y: midY - 8))
                    path.addLine(to: CGPoint(x: midX, y: midY + 8))
                }
                .stroke(Color.white.opacity(0.35), lineWidth: 0.8)

                // Detected checkerboard peak reticles
                if viewModel.showFFTPeakMarkers {
                    ForEach(visiblePeaks(fft)) { peak in
                        Circle()
                            .strokeBorder(peak.isHarmonicGrid ? Color.red : Color.yellow, lineWidth: 1.2)
                            .frame(width: peak.isHarmonicGrid ? 11 : 8, height: peak.isHarmonicGrid ? 11 : 8)
                            .position(
                                x: peak.normalizedX * geo.size.width,
                                y: peak.normalizedY * geo.size.height
                            )
                    }
                }
            }
        }
    }

    private func visiblePeaks(_ fft: FFTInspectionData) -> [FrequencyPeak] {
        switch viewModel.fftSpectrumMode {
        case .before: return fft.detectedPeaks
        case .after: return fft.peaksAfter
        case .split:
            return fft.detectedPeaks.filter { $0.normalizedX < Double(fftSplit) }
                + fft.peaksAfter.filter { $0.normalizedX >= Double(fftSplit) }
        }
    }

    private func metricCard(title: String, value: String, subtitle: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
            Text(subtitle)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func severityBar(label: String, value: Double, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.09))
                    Capsule()
                        .fill(color)
                        .frame(width: max(4, geo.size.width * CGFloat(min(max(value / 100.0, 0), 1))))
                }
            }
            .frame(height: 7)

            Text(String(format: "%3.0f%%", value))
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.88))
                .frame(width: 34, alignment: .trailing)
        }
    }
}
