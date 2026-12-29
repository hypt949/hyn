import DeArtifactCore
import SwiftUI

/// Right-hand pro studio inspector housing Presets, all 4 Artifact Removal engines, and optional CoreML slot.
public struct ControlSidebarView: View {
    @ObservedObject var viewModel: StudioViewModel

    @State private var expandCheckerboardExpert = false
    @State private var expandVAEExpert = false
    @State private var expandGrainExpert = false
    @State private var expandHFExpert = false
    @State private var expandCoreML = false
    @State private var lensDeviceID = LensDevice.generic.id
    @State private var lensCamera = LensCamera.main
    @State private var customLensDevices = LensDeviceStore().load()
    @State private var newLensName = ""
    private let lensStore = LensDeviceStore()

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    private func lipControls(_ portrait: Binding<PortraitSettings>) -> some View {
        let lip = Binding<LipSettings>(
            get: { portrait.wrappedValue.lips ?? LipSettings() },
            set: { portrait.wrappedValue.lips = $0 })
        return DisclosureGroup("입술") {
            Toggle("입술 보정", isOn: Binding(
                get: { portrait.wrappedValue.lips != nil },
                set: { portrait.wrappedValue.lips = $0 ? LipSettings() : nil }))
            if portrait.wrappedValue.lips != nil {
                SliderRow("전체 강도", value: lip.strength, defaultValue: 0.7)
                SliderRow("형태 비대칭", value: lip.shape, defaultValue: 0)
                SliderRow("광택 완화", value: lip.gloss, defaultValue: 0.25)
                SliderRow("입술 주름", value: lip.folds, defaultValue: 0.4)
                SliderRow("채도 감소", value: lip.saturation, defaultValue: 0.15)
                SliderRow("경계 부드럽게", value: lip.boundary, defaultValue: 0.25)
                SliderRow("사진 전체 입자", value: lip.grain, defaultValue: 0)
            }
            Text("입술 감지 시 적용됩니다. 옆얼굴과 가려진 입은 결과를 확인하세요.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var portraitCard: some View {
        let p = Binding<PortraitSettings>(
            get: { viewModel.parameters.portrait ?? PortraitSettings() },
            set: { viewModel.parameters.portrait = $0 }
        )
        return VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { viewModel.parameters.portrait?.enabled == true },
                                 set: { p.wrappedValue.enabled = $0 })) {
                Label("피부 · 입술 · 머리카락", systemImage: "person.crop.square").font(.headline)
            }.toggleStyle(.switch)
            if p.wrappedValue.enabled && viewModel.parameters.portrait != nil {
                Toggle("감지된 얼굴과 주변만", isOn: p.faceOnly)
                Text(p.wrappedValue.faceOnly ? "얼굴을 찾지 못하면 이 단계는 건너뜁니다." : "화면 전체에 적용해 배경 무늬도 바뀔 수 있습니다.")
                    .font(.caption).foregroundStyle(.secondary)
                SliderRow("투명 피부 · 혈색", value: Binding(
                    get: { p.wrappedValue.clearSkin ?? 0 },
                    set: { p.wrappedValue.clearSkin = $0 }), defaultValue: 0)
                SliderRow("피부 결 복원 · 모공 합성", value: p.pores, defaultValue: 0.46)
                SliderRow("모공 크기", value: p.scale, defaultValue: 0.4)
                lipControls(p)
                SliderRow("머리카락 연결 · 가닥 강조", value: p.hair, defaultValue: 0.55)
            }
        }.padding(12).background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }

    private var customLens: CustomLensDevice? {
        customLensDevices.first { "custom:" + $0.name == lensDeviceID }
    }

    private var lensDevice: LensDevice {
        LensDevice.phones.first { $0.id == lensDeviceID } ?? .generic
    }

    @ViewBuilder
    private func lensDevicePicker(_ l: Binding<LensSettings>) -> some View {
        Picker("기종", selection: Binding(get: { lensDeviceID }, set: { id in
            lensDeviceID = id
            if let custom = customLens {
                l.wrappedValue = custom.settings
                return
            }
            if !lensDevice.cameras.contains(lensCamera) { lensCamera = .main }
            l.wrappedValue = lensDevice.settings(for: lensCamera)
        })) {
            Text(LensDevice.generic.id).tag(LensDevice.generic.id)
            ForEach(LensDevice.phones) { Text($0.id).tag($0.id) }
            ForEach(customLensDevices) { Text("★ " + $0.name).tag("custom:" + $0.name) }
        }
        if customLens == nil {
            // Buttons rather than a segmented picker so re-tapping restores the values.
            HStack {
                ForEach(lensDevice.cameras, id: \.self) { camera in
                    Button(camera.rawValue) {
                        lensCamera = camera
                        l.wrappedValue = lensDevice.settings(for: camera)
                    }
                    .tint(camera == lensCamera ? Color.accentColor : nil)
                    .fontWeight(camera == lensCamera ? .bold : .regular)
                    .buttonStyle(.bordered)
                }
            }.controlSize(.small)
        }
        if l.wrappedValue != (customLens?.settings ?? lensDevice.settings(for: lensCamera)) {
            Text("선택한 기종 값에서 직접 조절한 상태입니다.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if lensDevice != .generic && customLens == nil {
            Text("기종 값은 실측이 아닌 추정값입니다.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func lensDeviceSaver(_ lens: LensSettings) -> some View {
        HStack {
            TextField("내 기종 이름", text: $newLensName)
            Button("저장") {
                let name = newLensName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let list = try? lensStore.save(name: name, settings: lens) else { return }
                customLensDevices = list
                lensDeviceID = "custom:" + name
                newLensName = ""
            }
            .disabled(newLensName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.controlSize(.small)
        if let custom = customLens {
            Button("‘\(custom.name)’ 삭제", role: .destructive) {
                guard let list = try? lensStore.delete(name: custom.name) else { return }
                customLensDevices = list
                lensDeviceID = LensDevice.generic.id
            }.controlSize(.small)
        }
    }

    private var lensCard: some View {
        let l = Binding<LensSettings>(
            get: { viewModel.parameters.lens ?? LensSettings() },
            set: { viewModel.parameters.lens = $0 }
        )
        return VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { viewModel.parameters.lens?.enabled == true },
                                 set: { l.wrappedValue.enabled = $0 })) {
                Label("렌즈 시뮬레이션", systemImage: "camera.aperture").font(.headline)
            }.toggleStyle(.switch)
            if viewModel.parameters.lens?.enabled == true {
                lensDevicePicker(l)
                SliderRow("왜곡  − 핀쿠션 / + 배럴", value: l.distortion, in: -1...1, defaultValue: 0.08)
                SliderRow("주변부 광량 저하", value: l.falloff, defaultValue: 0.23)
                SliderRow("색수차", value: l.aberration, defaultValue: 0.12)
                SliderRow("주변부 흐림", value: l.softness, defaultValue: 0.22)
                lensDeviceSaver(l.wrappedValue)
            }
        }.padding(12).background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }

    private var photoCard: some View {
        let photo = Binding<PhotoSettings>(
            get: { viewModel.parameters.photo ?? PhotoSettings() },
            set: { viewModel.parameters.photo = $0 }
        )
        let enabled = Binding<Bool>(
            get: { viewModel.parameters.photo?.enabled == true },
            set: { photo.wrappedValue.enabled = $0 }
        )
        return VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: enabled) {
                Label("자연스러운 사진", systemImage: "camera.filters").font(.headline)
            }.toggleStyle(.switch)
            if enabled.wrappedValue {
                SliderRow("작은 네모·점 제거", value: photo.spots, defaultValue: 0.65)
                SliderRow("그라데이션 띠 완화", value: photo.bands, defaultValue: 0.45)
                SliderRow("색 얼룩 완화", value: photo.blotches, defaultValue: 0.55)
                SliderRow("미세 입자 추가", value: photo.grain, defaultValue: 0)
                Text("피부나 하늘이 너무 매끈할 때만 입자를 조금 추가하세요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Sticky Header: Presets + Global Bypass
            presetSection
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Color(red: 0.12, green: 0.125, blue: 0.15))

            Divider().opacity(0.15)

            ScrollView {
                VStack(spacing: 12) {
                    DisclosureGroup("내보내기 · " + viewModel.exportSettings.metadataMode.rawValue) {
                        Picker("포맷", selection: $viewModel.exportSettings.format) {
                            ForEach(ExportFormat.allCases) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented)
                        MetadataPicker(settings: $viewModel.exportSettings)
                    }.padding(10)
                    if NativeRestore.installed {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("Real-ESRGAN · 원본 크기 복원", isOn: Binding(
                                get: { viewModel.parameters.restoration != nil },
                                set: { viewModel.parameters.restoration = $0 ? 0.60 : nil }
                            )).toggleStyle(.switch).controlSize(.small)
                            if viewModel.parameters.restoration != nil {
                                SliderRow("복원 강도", value: Binding(
                                    get: { viewModel.parameters.restoration ?? 0 },
                                    set: { viewModel.parameters.restoration = $0 }
                                ), defaultValue: 0.60)
                            }
                        }.padding(10)
                    }
                    ScenePanel(vm: viewModel)
                    portraitCard
                    lensCard
                    photoCard

                    // Stage 1: Checkerboard Artifacts
                    checkerboardCard

                    // Stage 2: VAE Artifacts
                    vaeCard

                    // Stage 3: AI Grain
                    aiGrainCard

                    // Stage 4: High-Frequency Artifacts & Ringing
                    highFrequencyCard

                    // Stage 5 (Optional): CoreML Neural Refiner
                    coreMLCard
                }
                .padding(14)
            }

            Divider().opacity(0.15)

            // Footer Actions
            HStack(spacing: 10) {
                Button {
                    viewModel.resetParameters()
                } label: {
                    Label("초기화", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Toggle(isOn: $viewModel.bypassAll) {
                    Text("전체 바이패스")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .tint(.orange)

                Spacer()

                Button {
                    viewModel.exportCurrentImagePanel()
                } label: {
                    Label("내보내기", systemImage: "square.and.arrow.up")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .controlSize(.regular)
                .disabled(viewModel.sourceAsset == nil || viewModel.isProcessing)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(red: 0.12, green: 0.125, blue: 0.15))
        }
        .background(Color(red: 0.10, green: 0.105, blue: 0.125))
        .sheet(isPresented: $viewModel.showSavePresetAlert) {
            savePresetSheet
        }
    }

    // MARK: - Presets Header

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("모델 / 목적별 프리셋", systemImage: "slider.horizontal.below.square.filled.and.square")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    viewModel.showSavePresetAlert = true
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 13))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.cyan)
                .help("현재 설정을 사용자 프리셋으로 저장")
            }

            Menu {
                Section("생성 모델별") {
                    ForEach(viewModel.builtInPresets.filter { $0.category == .model }) { preset in
                        Button {
                            viewModel.applyPreset(preset)
                        } label: {
                            Text(preset.name)
                        }
                    }
                }
                Section("목적별") {
                    ForEach(viewModel.builtInPresets.filter { $0.category == .workflow }) { preset in
                        Button {
                            viewModel.applyPreset(preset)
                        } label: {
                            Text(preset.name)
                        }
                    }
                }
                if !viewModel.customPresets.isEmpty {
                    Section("사용자 프리셋") {
                        ForEach(viewModel.customPresets) { preset in
                            Button {
                                viewModel.applyPreset(preset)
                            } label: {
                                Text(preset.name)
                            }
                        }
                    }
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selectedPreset?.name ?? "사용자 맞춤 설정")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(selectedPreset?.subtitle ?? "슬라이더가 수동 조정되었습니다")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
            }
            .menuStyle(.borderlessButton)

            if let selected = selectedPreset, !selected.isBuiltIn {
                HStack {
                    Spacer()
                    Button(role: .destructive) {
                        viewModel.deleteCustomPreset(selected)
                    } label: {
                        Label("이 커스텀 프리셋 삭제", systemImage: "trash")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.red.opacity(0.85))
                }
            }
        }
    }

    private var selectedPreset: ArtifactPreset? {
        guard let id = viewModel.selectedPresetID else { return nil }
        return viewModel.allPresets.first { $0.id == id }
    }

    // MARK: - Stage 1 Card: Checkerboard Artifacts

    private var checkerboardCard: some View {
        stageCard(
            title: "Checkerboard 제거",
            subtitle: "2D FFT 적응형 노치 · 업샘플링 격자 제거",
            icon: "grid",
            accent: .purple,
            timingMs: viewModel.timings.checkerboardMs,
            isEnabled: $viewModel.parameters.checkerboard.enabled
        ) {
            SliderRow(
                "제거 강도 (Notch Strength)",
                value: $viewModel.parameters.checkerboard.strength,
                in: 0...1,
                defaultValue: 0.72,
                accentColor: .purple
            )
            SliderRow(
                "피크 감지 민감도",
                value: $viewModel.parameters.checkerboard.sensitivity,
                in: 0...1,
                defaultValue: 0.55,
                accentColor: .purple
            )

            DisclosureGroup("세부 설정", isExpanded: $expandCheckerboardExpert) {
                VStack(spacing: 8) {
                    SliderRow(
                        "노치 반경 (Sigma)",
                        value: $viewModel.parameters.checkerboard.notchRadius,
                        in: 1.0...5.5,
                        defaultValue: 2.4,
                        format: .pixels,
                        accentColor: .purple
                    )
                    SliderRow(
                        "저주파 원본 구조 보호",
                        value: $viewModel.parameters.checkerboard.lowFreqProtection,
                        in: 0.08...0.32,
                        defaultValue: 0.14,
                        accentColor: .purple
                    )
                    Toggle("크로마(Cb/Cr) 컬러 체커보드 포함", isOn: $viewModel.parameters.checkerboard.includeChroma)
                        .font(.system(size: 11))
                        .toggleStyle(.checkbox)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 6)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Stage 2 Card: VAE Artifacts

    private var vaeCard: some View {
        stageCard(
            title: "VAE 아티팩트 제거",
            subtitle: "8×8 잠재블록 · 색번짐 프린징 · 미세 뭉개짐",
            icon: "square.grid.3x3",
            accent: .cyan,
            timingMs: viewModel.timings.vaeMs,
            isEnabled: $viewModel.parameters.vae.enabled
        ) {
            SliderRow(
                "전체 VAE 보정 강도",
                value: $viewModel.parameters.vae.strength,
                in: 0...1,
                defaultValue: 0.60,
                accentColor: .cyan
            )
            SliderRow(
                "8×8 잠재 격자 디블로킹",
                value: $viewModel.parameters.vae.deblock8x8,
                in: 0...1,
                defaultValue: 0.65,
                accentColor: .cyan
            )
            SliderRow(
                "윤곽 색수차 / 프린징 억제",
                value: $viewModel.parameters.vae.chromaFringe,
                in: 0...1,
                defaultValue: 0.70,
                accentColor: .cyan
            )

            DisclosureGroup("세부 설정", isExpanded: $expandVAEExpert) {
                VStack(spacing: 8) {
                    SliderRow(
                        "VAE 미세 웜(Squiggle) 정돈",
                        value: $viewModel.parameters.vae.microSquiggle,
                        in: 0...1,
                        defaultValue: 0.45,
                        accentColor: .cyan
                    )
                    Toggle("8×8 격자 위치 자동 감지", isOn: Binding(
                        get: { viewModel.parameters.vae.automaticGrid ?? false },
                        set: { viewModel.parameters.vae.automaticGrid = $0 }
                    ))
                    .help("감지가 불확실한 축은 아래 수동 값을 사용합니다.")
                    HStack(spacing: 12) {
                        Stepper(
                            "격자 위상 X: \(viewModel.parameters.vae.gridPhaseX)",
                            value: $viewModel.parameters.vae.gridPhaseX,
                            in: 0...7
                        )
                        .font(.system(size: 10.5, design: .monospaced))
                        .controlSize(.small)

                        Stepper(
                            "Y: \(viewModel.parameters.vae.gridPhaseY)",
                            value: $viewModel.parameters.vae.gridPhaseY,
                            in: 0...7
                        )
                        .font(.system(size: 10.5, design: .monospaced))
                        .controlSize(.small)
                    }
                    .help("크롭된 AI 이미지에서 8×8 VAE 격자 경계가 밀렸을 때 오프셋을 맞춥니다.")
                }
                .padding(.top, 6)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Stage 3 Card: AI Grain

    private var aiGrainCard: some View {
        stageCard(
            title: "AI Grain 제거",
            subtitle: "크로마 색얼룩 제거 · GPU 패치 NLM 디노이즈",
            icon: "aqi.medium",
            accent: .green,
            timingMs: viewModel.timings.aiGrainMs,
            isEnabled: $viewModel.parameters.aiGrain.enabled
        ) {
            SliderRow(
                "AI 그레인 제거 강도",
                value: $viewModel.parameters.aiGrain.strength,
                in: 0...1,
                defaultValue: 0.55,
                accentColor: .green
            )
            SliderRow(
                "컬러 스페클(Chroma) 억제",
                value: $viewModel.parameters.aiGrain.chromaDenoise,
                in: 0...1,
                defaultValue: 0.80,
                accentColor: .green
            )
            SliderRow(
                "휘도(Luma) 모래 질감 제거",
                value: $viewModel.parameters.aiGrain.lumaDenoise,
                in: 0...1,
                defaultValue: 0.50,
                accentColor: .green
            )

            DisclosureGroup("세부 설정", isExpanded: $expandGrainExpert) {
                VStack(spacing: 8) {
                    SliderRow(
                        "암부(Shadow) 노이즈 집중 부스트",
                        value: $viewModel.parameters.aiGrain.shadowBoost,
                        in: 0...1.5,
                        defaultValue: 0.65,
                        format: .decimal(2),
                        accentColor: .green
                    )
                    SliderRow(
                        "자연 질감(피부/직물) 보존",
                        value: $viewModel.parameters.aiGrain.textureRetention,
                        in: 0...0.5,
                        defaultValue: 0.18,
                        accentColor: .green
                    )
                }
                .padding(.top, 6)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Stage 4 Card: High-Frequency Artifacts

    private var highFrequencyCard: some View {
        stageCard(
            title: "High-Frequency 아티팩트 제거",
            subtitle: "구조 텐서 기반 고주파 노이즈 & CFG 링잉 억제",
            icon: "waveform",
            accent: .orange,
            timingMs: viewModel.timings.highFreqMs,
            isEnabled: $viewModel.parameters.highFrequency.enabled
        ) {
            SliderRow(
                "고주파 피즈(Fizz) 억제",
                value: $viewModel.parameters.highFrequency.strength,
                in: 0...1,
                defaultValue: 0.50,
                accentColor: .orange
            )
            SliderRow(
                "안티 링잉 (CFG 과샤프닝 할로)",
                value: $viewModel.parameters.highFrequency.deringStrength,
                in: 0...1,
                defaultValue: 0.55,
                accentColor: .orange
            )

            DisclosureGroup("세부 설정", isExpanded: $expandHFExpert) {
                VStack(spacing: 8) {
                    SliderRow(
                        "윤곽/머리카락 방향성 보호",
                        value: $viewModel.parameters.highFrequency.edgeProtection,
                        in: 0...1,
                        defaultValue: 0.80,
                        accentColor: .orange
                    )
                    SliderRow(
                        "초고주파(1-2px) 집중도",
                        value: $viewModel.parameters.highFrequency.fineScaleFocus,
                        in: 0...1,
                        defaultValue: 0.65,
                        accentColor: .orange
                    )
                    SliderRow(
                        "자연 선명도(Coherent Clarity) 복원",
                        value: $viewModel.parameters.highFrequency.detailRestore,
                        in: 0...1,
                        defaultValue: 0.22,
                        accentColor: .orange
                    )
                }
                .padding(.top, 6)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Stage 5 Card: Optional CoreML AI Refiner

    private var coreMLCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(isExpanded: $expandCoreML) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Toggle("CoreML 모델 활성화", isOn: $viewModel.parameters.coreML.enabled)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                        Button("모델 선택...") {
                            viewModel.pickCoreMLModel()
                        }
                        .controlSize(.small)
                    }

                    if let path = viewModel.parameters.coreML.modelPath {
                        HStack(spacing: 6) {
                            Image(systemName: "cube.transparent")
                                .foregroundStyle(.pink)
                            Text(URL(fileURLWithPath: path).lastPathComponent)
                                .font(.system(size: 11, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                viewModel.parameters.coreML.modelPath = nil
                                viewModel.parameters.coreML.enabled = false
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(6)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    } else {
                        Text("선택 사항: Apple Neural Engine에서 실행되는 이미지 복원용 .mlpackage / .mlmodelc 모델을 연결할 수 있습니다.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }

                    SliderRow(
                        "CoreML 블렌드 강도",
                        value: $viewModel.parameters.coreML.blend,
                        in: 0...1,
                        defaultValue: 0.65,
                        accentColor: .pink
                    )
                    .disabled(!viewModel.parameters.coreML.enabled)
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain.head.profile")
                        .foregroundStyle(.pink)
                    Text("CoreML 뉴럴 리파이너 (선택)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                    Spacer()
                    if viewModel.timings.coreMLMs > 0 {
                        Text(String(format: "%.0f ms", viewModel.timings.coreMLMs))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.pink)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Reusable Stage Card Chrome

    private func stageCard<Content: View>(
        title: String,
        subtitle: String,
        icon: String,
        accent: Color,
        timingMs: Double,
        isEnabled: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isEnabled.wrappedValue ? accent : .secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        (isEnabled.wrappedValue ? accent : Color.gray).opacity(0.16),
                        in: RoundedRectangle(cornerRadius: 6)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(isEnabled.wrappedValue ? .white : .secondary)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                Spacer()

                if isEnabled.wrappedValue && timingMs > 0.1 {
                    Text(String(format: "%.0fms", timingMs))
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(accent.opacity(0.9))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.12), in: Capsule())
                }

                Toggle("", isOn: isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(accent)
            }

            if isEnabled.wrappedValue {
                VStack(spacing: 9) {
                    content()
                }
                .opacity(viewModel.bypassAll ? 0.45 : 1.0)
            }
        }
        .padding(12)
        .background(Color.white.opacity(isEnabled.wrappedValue ? 0.05 : 0.025), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    isEnabled.wrappedValue ? accent.opacity(0.26) : Color.white.opacity(0.06),
                    lineWidth: 1
                )
        )
    }

    // MARK: - Save Custom Preset Modal Sheet

    private var savePresetSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("새 커스텀 프리셋 저장")
                .font(.headline)

            TextField("프리셋 이름 (예: My Flux Portrait)", text: $viewModel.newPresetName)
                .textFieldStyle(.roundedBorder)

            TextField("설명 (선택)", text: $viewModel.newPresetSubtitle)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("취소") {
                    viewModel.showSavePresetAlert = false
                }
                .keyboardShortcut(.cancelAction)

                Button("저장") {
                    viewModel.saveCurrentAsCustomPreset()
                    viewModel.showSavePresetAlert = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.newPresetName.trimmingCharacters(in: .whitespaces).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}
