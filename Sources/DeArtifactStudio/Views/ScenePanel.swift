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
        Group {
        SectionCard(title: tr("정밀 보정"), subtitle: tr("반복 무늬·눈·인물 경계·명암 보정"), icon: "slider.horizontal.3", accent: .orange,
                    isOn: Binding(get: { vm.parameters.scene?.enabled == true },
                                  set: { scene.wrappedValue.enabled = $0 })) {
            do {
                DisclosureGroup(tr("눈 · 머리카락 · 질감")) {
                    VStack(spacing: 9) {
                        row(tr("홍채 방사형 무늬 완화"), \.iris)
                        row(tr("양쪽 눈 반사광 정렬"), \.glint)
                        row(tr("속눈썹 뭉침 완화"), \.lashes)
                        row(tr("인물 경계의 떠 있는 잔머리"), \.flyaway)
                        row(tr("인물 경계의 밝은 테두리"), \.halo)
                        row(tr("이마·볼 광택 완화"), \.shine)
                        row(tr("입술·치아 경계 강조"), \.mouth)
                        row(tr("4·8·16픽셀 반복 무늬"), \.texture)
                        row(tr("이중 윤곽 완화"), \.echoes)
                    }.padding(.top, 6)
                }
                DisclosureGroup(tr("심도 · 보케 · 움직임")) {
                    VStack(spacing: 9) {
                        row(tr("심도 흐림"), \.defocus)
                        if !FileManager.default.fileExists(atPath: SceneSettings.modelURL.path) {
                            Text(tr("심도 모델 설치 방법은 README를 확인하세요.")).font(Theme.Font.caption).foregroundStyle(.secondary)
                        }
                        row(tr("초점 위치  멀리 ↔ 가까이"), \.focus)
                        row(tr("선명하게 유지할 깊이 범위"), \.focusBand)
                        row(tr("보케 밝기"), \.bokeh)
                        row(tr("방향성 모션 블러"), \.motion)
                        row(tr("이동 방향 (°)"), \.angle, -90...90)
                        Text(tr("심도 흐림이 0이면 모션 블러가 전체에 적용됩니다.")).font(Theme.Font.caption).foregroundStyle(.secondary)
                    }.padding(.top, 6)
                }
                DisclosureGroup(tr("명암 · 원근")) {
                    VStack(spacing: 9) {
                        row(tr("과도한 국부 대비 완화"), \.tone)
                        row(tr("하이라이트 압축"), \.highlights)
                        row(tr("암부 밝기 복원"), \.shadows)
                        row(tr("깊이 경계의 접촉 그림자"), \.contact)
                        row(tr("그림자 방향 (°)"), \.direction, -180...180)
                        row(tr("수직 원근"), \.vertical, -1...1)
                        row(tr("수평 원근"), \.horizontal, -1...1)
                    }.padding(.top, 6)
                }
            }
        }
        SectionCard(title: tr("부분 수정"), icon: "bandage", accent: .mint, isOn: $vm.editingPatch) {
            do {
                Picker(tr("도구"),selection:$vm.patchMode) {
                    ForEach(LocalPatch.Mode.allCases,id: \.self) { Text(tr($0.rawValue)).tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
                Text(vm.patchMode == .clone ? tr("복사할 곳에서 바꿀 곳까지 드래그하세요.") : tr("수정할 곳을 클릭하세요."))
                    .font(Theme.Font.caption).foregroundStyle(.secondary)
                SliderRow(tr("반경 · 짧은 변 기준"),value:$vm.patchRadius,in:0.005...0.2,defaultValue:0.035)
                SliderRow(tr("강도"),value:$vm.patchStrength,defaultValue:0.7)
                SliderRow(tr("세로 비율"),value:$vm.patchAspect,in:0.08...1,defaultValue:1)
                SliderRow(tr("회전 (°)"),value:$vm.patchAngle,in:-180...180,defaultValue:0,format:.decimal(0))
                if vm.patchMode == .clone {
                    Toggle(tr("좌우 반전 복제"), isOn:$vm.mirrorPatch)
                    SliderRow(tr("복제 배율"),value:$vm.patchScale,in:0.3...3,defaultValue:1,format:.decimal(2))
                }
            }
            if !vm.patches.isEmpty {
                HStack {
                    Text(tr("현재 사진 · {0}/120", "\(vm.patches.count)")).font(Theme.Font.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("실행 취소")) { vm.patches.removeLast() }
                }
            }
        }
        }
        }
    }
