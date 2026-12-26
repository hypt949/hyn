import DeArtifactCore
import SwiftUI

struct ScenePanel: View {
    @ObservedObject var vm: StudioViewModel
    private var scene: Binding<SceneSettings> {
        Binding(get: { vm.parameters.scene ?? SceneSettings() }, set: { vm.parameters.scene = $0 })
    }
    private func row(_ title: String, _ key: WritableKeyPath<SceneSettings, Float>,
                     _ range: ClosedRange<Float> = 0...1) -> some View {
        SliderRow(title, value: scene[dynamicMember:key], in: range,
                  defaultValue: SceneSettings()[keyPath:key], format: range.upperBound > 1 ? .decimal(0) : .percent)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { vm.parameters.scene?.enabled == true },
                                 set: { scene.wrappedValue.enabled = $0 })) {
                Label("정밀 보정", systemImage: "slider.horizontal.3").font(.headline)
            }.toggleStyle(.switch)
            if vm.parameters.scene?.enabled == true {
                DisclosureGroup("눈 · 머리카락 · 질감") {
                    VStack(spacing: 9) {
                        row("홍채 방사형 무늬 완화", \.iris)
                        row("양쪽 눈 반사광 정렬", \.glint)
                        row("속눈썹 뭉침 완화", \.lashes)
                        row("인물 경계의 떠 있는 잔머리", \.flyaway)
                        row("인물 경계의 밝은 테두리", \.halo)
                        row("이마·볼 광택 완화", \.shine)
                        row("입술·치아 경계 강조", \.mouth)
                        row("4·8·16픽셀 반복 무늬", \.texture)
                        row("이중 윤곽 완화", \.echoes)
                    }.padding(.top, 6)
                }
                DisclosureGroup("심도 · 보케 · 움직임") {
                    VStack(spacing: 9) {
                        row("심도 흐림", \.defocus)
                        if !FileManager.default.fileExists(atPath: SceneSettings.modelURL.path) {
                            Text("심도 모델 설치 방법은 README를 확인하세요.").font(.caption)
                        }
                        row("초점 위치  멀리 ↔ 가까이", \.focus)
                        row("선명하게 유지할 깊이 범위", \.focusBand)
                        row("보케 밝기", \.bokeh)
                        row("방향성 모션 블러", \.motion)
                        row("이동 방향 (°)", \.angle, -90...90)
                        Text("심도 흐림이 0이면 모션 블러가 전체에 적용됩니다.").font(.caption)
                    }.padding(.top, 6)
                }
                DisclosureGroup("명암 · 원근") {
                    VStack(spacing: 9) {
                        row("과도한 국부 대비 완화", \.tone)
                        row("하이라이트 압축", \.highlights)
                        row("암부 밝기 복원", \.shadows)
                        row("깊이 경계의 접촉 그림자", \.contact)
                        row("그림자 방향 (°)", \.direction, -180...180)
                        row("수직 원근", \.vertical, -1...1)
                        row("수평 원근", \.horizontal, -1...1)
                    }.padding(.top, 6)
                }
            }
            Divider()
            Toggle("부분 수정", isOn: $vm.editingPatch).toggleStyle(.switch)
            if vm.editingPatch {
                Picker("도구",selection:$vm.patchMode) {
                    ForEach(LocalPatch.Mode.allCases,id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
                Text(vm.patchMode == .clone ? "복사할 곳에서 바꿀 곳까지 드래그하세요." : "수정할 곳을 클릭하세요.")
                    .font(.caption)
                SliderRow("반경 · 짧은 변 기준",value:$vm.patchRadius,in:0.005...0.2,defaultValue:0.035)
                SliderRow("강도",value:$vm.patchStrength,defaultValue:0.7)
                SliderRow("세로 비율",value:$vm.patchAspect,in:0.08...1,defaultValue:1)
                SliderRow("회전 (°)",value:$vm.patchAngle,in:-180...180,defaultValue:0,format:.decimal(0))
                if vm.patchMode == .clone {
                    Toggle("좌우 반전 복제", isOn:$vm.mirrorPatch)
                    SliderRow("복제 배율",value:$vm.patchScale,in:0.3...3,defaultValue:1,format:.decimal(2))
                }
            }
            if !vm.patches.isEmpty {
                HStack {
                    Text("현재 사진 · \(vm.patches.count)/120").font(.caption)
                    Spacer()
                    Button("실행 취소") { vm.patches.removeLast() }
                }
            }
        }
        .controlSize(.small).padding(12)
        .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }
}
