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
        ScrollView {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Label(tr("FFT 스펙트럼"), systemImage: "waveform.and.magnifyingglass")
                    .font(.headline)
                    .lineLimit(1)
                    .fixedSize()
                Spacer()
                GlassTabs(items: FFTSpectrumMode.allCases, selection: $viewModel.fftSpectrumMode) { tr($0.rawValue) }
                    .frame(maxWidth: 330)
                Toggle(tr("피크 표시"), isOn: $viewModel.showFFTPeakMarkers)
                    .toggleStyle(.checkbox)
                    .fixedSize()
                Button {
                    withAnimation(Theme.motion) { viewModel.showFFTInspector = false }
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .help(tr("닫기"))
            }

            if let fft = viewModel.fftInspection {
                HStack(alignment: .top, spacing: 16) {
                    spectrumCanvas(fft: fft)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(minWidth: 120, maxWidth: 520)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(tr("측정값")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        groupBox {
                            row(tr("피크"), "\(fft.detectedPeaks.count) → \(fft.peaksAfter.count)",
                                good: !fft.detectedPeaks.isEmpty && fft.peaksAfter.isEmpty)
                            Divider()
                            row(tr("고조파"), "\(fft.detectedPeaks.filter(\.isHarmonicGrid).count) → \(fft.peaksAfter.filter(\.isHarmonicGrid).count)")
                            Divider()
                            row(tr("평균 감쇠"), String(format: "%.1f dB", fft.attenuationDB))
                                .help(tr("원본 피크 위치의 평균 진폭 감쇠량입니다. 피크 수가 같아도 강도는 줄어들 수 있습니다."))
                            Divider()
                            row(tr("해상도"), "\(fft.fftSize) × \(fft.fftSize)")
                            Divider()
                            row(tr("연산 시간"), String(format: "%.1f ms", viewModel.timings.checkerboardMs))
                        }

                        Text(tr("주기 아티팩트 지수")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.top, 6)
                        groupBox {
                            severityBar(label: tr("보정 전"), value: fft.severityBefore)
                            Divider()
                            severityBar(label: tr("보정 후"), value: fft.severityAfter)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(tr("중앙(DC)은 자연스러운 저주파 형태이며, 외곽·모서리의 밝은 점(빨간 표적)이 업샘플러·VAE의 체커보드(2×2 / 4×4) 주기 스파이크입니다."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(tr("이미지를 열면 실시간 2D FFT 주파수 스펙트럼과 체커보드 피크가 표시됩니다."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 100)
            }
        }
        .padding(14)
        }
        .background(.background)
        .overlay(alignment: .top) { Divider() }
    }

    private func groupBox<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 8) { content() }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func row(_ label: String, _ value: String, good: Bool = false) -> some View {
        HStack {
            Text(label)
            Spacer()
            if good { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            Text(value).monospacedDigit().foregroundStyle(.secondary)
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

    private func severityBar(label: String, value: Double) -> some View {
        HStack(spacing: 12) {
            Text(label).frame(width: 64, alignment: .leading)
            ProgressView(value: min(max(value / 100, 0), 1))
                .progressViewStyle(.linear)
            Text(String(format: "%.0f%%", value))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }
}
