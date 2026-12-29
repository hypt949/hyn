import SwiftUI
import DeArtifactCore

struct MetadataPicker: View {
    @Binding var settings: ExportSettings
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(tr("내보내기 메타데이터")).font(.caption.bold())
            Picker(tr("메타데이터"), selection: $settings.metadataMode) {
                ForEach(MetadataMode.allCases, id: \.self) { Text(tr($0.rawValue)).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            switch settings.metadataMode {
            case .keep:
                Text(tr("원본 위치 정보와 PNG 프롬프트가 포함될 수 있습니다."))
            case .strip:
                Text(tr("원본 EXIF·GPS·프롬프트를 복사하지 않습니다."))
            case .synthetic:
                Picker(tr("기종"), selection: $settings.selectedCamera) {
                    ForEach(VirtualCamera.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Button(tr("iPhone 기본 · 1× 자동")) {
                    settings.selectedLens = .main
                }
                Text(tr("기종·렌즈 정보 · C2PA 촬영 인증 없음"))
                Picker(tr("렌즈"), selection: $settings.selectedLens) {
                    ForEach(settings.selectedCamera.lenses, id: \.self) { lens in
                        let mm = settings.selectedCamera.specs(lens).mm
                        Text(tr(lens.rawValue) + (mm.map { " \($0)mm" } ?? "")).tag(lens)
                    }
                }
                let stops = settings.selectedCamera.specs(settings.selectedLens).stops
                if stops.count > 1 {
                    Picker(tr("조리개"), selection: $settings.selectedStop) {
                        ForEach(stops, id: \.self) { Text("ƒ/" + String($0)).tag($0) }
                    }
                }
                Text("ƒ/" + String(settings.selectedStop) + tr(" · 35mm 환산 · 합성 정보만 기록"))
            }
        }.font(.caption).controlSize(.small).fixedSize(horizontal: false, vertical: true)
    }
}
