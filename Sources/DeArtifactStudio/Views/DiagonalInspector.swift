import DeArtifactCore
import SwiftUI

struct DiagonalGridToggle: View {
    @ObservedObject var vm: StudioViewModel
    @State private var expanded = false

    var body: some View {
        Toggle(tr("대각선 격자 제거"), isOn: Binding(
            get: { vm.parameters.diagonalGrid ?? false },
            set: { vm.parameters.diagonalGrid = $0 }
        ))
        .disabled(vm.parameters.residualStrength == nil)

        if vm.parameters.diagonalGrid == true, (vm.parameters.residualStrength ?? 0) > 0,
           !vm.bypassAll, let preview = vm.previewSourceImage {
            VStack(alignment: .leading, spacing: 8) {
                switch vm.gridReport {
                case .none:
                    if vm.isProcessing {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(tr("격자 검사 중…"))
                        }
                    }
                case .tooSmall:
                    Text(tr("짧은 변이 256px 이상인 사진을 선택하세요."))
                case .notFound:
                    Label(tr("미발견"), systemImage: "magnifyingglass")
                        .foregroundStyle(.secondary)
                case let .detected(reference, observed, map, period, angle, repeats):
                    Label(tr("반복 무늬 확인"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(repeats > 0 && angle == 0
                         ? String(format: "%.1f × %.1f px", period, Double(preview.height)/Double(repeats))
                         : String(format: "%.2f px  ·  %.1f°", period, angle))
                        .monospacedDigit()
                    HStack(spacing: 12) {
                        sample(reference, "기준 무늬")
                        sample(observed, "사진별 추정 무늬")
                    }
                    if let map {
                        DisclosureGroup(tr("패턴 지도 · 증폭"), isExpanded: $expanded) {
                            Image(decorative: map, scale: 1)
                                .resizable().scaledToFit().frame(maxHeight: 280)
                        }
                    }
                }
                if let source = vm.sourceAsset?.image, preview.width != source.width || preview.height != source.height {
                    Text(tr("축소 미리보기 기준")).foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        }
    }

    private func sample(_ image: CGImage, _ title: String) -> some View {
        VStack {
            Image(decorative: image, scale: 1)
                .resizable().interpolation(.none).scaledToFit()
                .frame(maxWidth: 118, maxHeight: 118)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            Text(tr(title)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
