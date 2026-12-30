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
    @State private var tab: InspectorTab = .artifacts

    enum InspectorTab: String, CaseIterable, Identifiable {
        case artifacts = "아티팩트", photo = "사진", output = "출력"
        var id: String { rawValue }
    }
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
        return DisclosureGroup(tr("입술")) {
            Toggle(tr("입술 보정"), isOn: Binding(
                get: { portrait.wrappedValue.lips != nil },
                set: { portrait.wrappedValue.lips = $0 ? LipSettings() : nil }))
            if portrait.wrappedValue.lips != nil {
                SliderRow(tr("전체 강도"), value: lip.strength, defaultValue: 0.7)
                SliderRow(tr("형태 비대칭"), value: lip.shape, defaultValue: 0)
                SliderRow(tr("광택 완화"), value: lip.gloss, defaultValue: 0.25)
                SliderRow(tr("입술 주름"), value: lip.folds, defaultValue: 0.4)
                SliderRow(tr("채도 감소"), value: lip.saturation, defaultValue: 0.15)
                SliderRow(tr("경계 부드럽게"), value: lip.boundary, defaultValue: 0.25)
                SliderRow(tr("사진 전체 입자"), value: lip.grain, defaultValue: 0)
            }
            Text(tr("입술 감지 시 적용됩니다. 옆얼굴과 가려진 입은 결과를 확인하세요."))
                .font(Theme.Font.caption).foregroundStyle(.secondary)
        }
    }

    private var portraitCard: some View {
        let p = Binding<PortraitSettings>(
            get: { viewModel.parameters.portrait ?? PortraitSettings() },
            set: { viewModel.parameters.portrait = $0 }
        )
        return SectionCard(title: tr("피부와 머리카락"), icon: "person.crop.square", accent: .pink,
                           isOn: Binding(get: { viewModel.parameters.portrait?.enabled == true },
                                         set: { p.wrappedValue.enabled = $0 })) {
            if viewModel.parameters.portrait != nil {
                Toggle(tr("감지된 얼굴과 주변만"), isOn: p.faceOnly)
                Hint(p.wrappedValue.faceOnly ? tr("얼굴을 찾지 못하면 이 단계는 건너뜁니다.") : tr("화면 전체에 적용해 배경 무늬도 바뀔 수 있습니다."))
                SliderRow(tr("투명 피부 · 혈색"), value: Binding(
                    get: { p.wrappedValue.clearSkin ?? 0 },
                    set: { p.wrappedValue.clearSkin = $0 }), defaultValue: 0)
                SliderRow(tr("피부 결 복원 · 모공 합성"), value: p.pores, defaultValue: 0.46)
                SliderRow(tr("모공 크기"), value: p.scale, defaultValue: 0.4)
                lipControls(p)
                SliderRow(tr("머리카락 연결 · 가닥 강조"), value: p.hair, defaultValue: 0.55)
            }
        }
    }

    private var customLens: CustomLensDevice? {
        customLensDevices.first { "custom:" + $0.name == lensDeviceID }
    }

    private var lensDevice: LensDevice {
        LensDevice.phones.first { $0.id == lensDeviceID } ?? .generic
    }

    @ViewBuilder
    private func lensDevicePicker(_ l: Binding<LensSettings>) -> some View {
        Picker(tr("기종"), selection: Binding(get: { lensDeviceID }, set: { id in
            lensDeviceID = id
            if let custom = customLens {
                l.wrappedValue = custom.settings
                return
            }
            if !lensDevice.cameras.contains(lensCamera) { lensCamera = .main }
            l.wrappedValue = lensDevice.settings(for: lensCamera)
        })) {
            Text(tr(LensDevice.generic.id)).tag(LensDevice.generic.id)
            ForEach(LensDevice.phones) { Text($0.id).tag($0.id) }
            ForEach(customLensDevices) { Text("★ " + $0.name).tag("custom:" + $0.name) }
        }
        if customLens == nil {
            // Buttons rather than a segmented picker so re-tapping restores the values.
            HStack {
                ForEach(lensDevice.cameras, id: \.self) { camera in
                    Button(tr(camera.rawValue)) {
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
            Text(tr("선택한 기종 값에서 직접 조절한 상태입니다."))
                .font(Theme.Font.caption).foregroundStyle(.secondary)
        }
        if lensDevice != .generic && customLens == nil {
            Text(tr("기종 값은 실측이 아닌 추정값입니다."))
                .font(Theme.Font.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func lensDeviceSaver(_ lens: LensSettings) -> some View {
        HStack {
            TextField(tr("내 기종 이름"), text: $newLensName)
            Button(tr("저장")) {
                let name = newLensName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let list = try? lensStore.save(name: name, settings: lens) else { return }
                customLensDevices = list
                lensDeviceID = "custom:" + name
                newLensName = ""
            }
            .disabled(newLensName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.controlSize(.small)
        if let custom = customLens {
            Button(tr("‘{0}’ 삭제", "\(custom.name)"), role: .destructive) {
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
        return SectionCard(title: tr("렌즈 시뮬레이션"), icon: "camera.aperture", accent: .teal,
                           isOn: Binding(get: { viewModel.parameters.lens?.enabled == true },
                                         set: { l.wrappedValue.enabled = $0 })) {
            do {
                lensDevicePicker(l)
                SliderRow(tr("왜곡  − 핀쿠션 / + 배럴"), value: l.distortion, in: -1...1, defaultValue: 0.08)
                SliderRow(tr("주변부 광량 저하"), value: l.falloff, defaultValue: 0.23)
                SliderRow(tr("색수차"), value: l.aberration, defaultValue: 0.12)
                SliderRow(tr("주변부 흐림"), value: l.softness, defaultValue: 0.22)
                lensDeviceSaver(l.wrappedValue)
            }
        }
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
        return SectionCard(title: tr("자연스러운 사진"), icon: "camera.filters", accent: .green, isOn: enabled) {
            do {
                SliderRow(tr("작은 네모·점 제거"), value: photo.spots, defaultValue: 0.65)
                SliderRow(tr("그라데이션 띠 완화"), value: photo.bands, defaultValue: 0.45)
                SliderRow(tr("색 얼룩 완화"), value: photo.blotches, defaultValue: 0.55)
                SliderRow(tr("미세 입자 추가"), value: photo.grain, defaultValue: 0)
                Hint(tr("피부나 하늘이 너무 매끈할 때만 입자를 조금 추가하세요."))
            }
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Sticky Header: Presets + Global Bypass
            presetSection
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

            GlassTabs(items: InspectorTab.allCases, selection: $tab) { tr($0.rawValue) }
                .padding(.horizontal, 14)
            .padding(.bottom, 8)

            Divider()

            Form {
                Group {
                    if tab == .output {
                    SectionCard(title: tr("내보내기"), subtitle: tr("메타데이터") + " · " + tr(viewModel.exportSettings.metadataMode.rawValue),
                                icon: "square.and.arrow.up") {
                        Picker(tr("포맷"), selection: $viewModel.exportSettings.format) {
                            ForEach(ExportFormat.allCases) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented)
                        MetadataPicker(settings: $viewModel.exportSettings)
                    }
                    if NativeRestore.installed {
                        SectionCard(title: "Real-ESRGAN", subtitle: tr("Real-ESRGAN · 원본 크기 복원"),
                                    icon: "sparkle.magnifyingglass", accent: .yellow,
                                    isOn: Binding(
                                        get: { viewModel.parameters.restoration != nil },
                                        set: { viewModel.parameters.restoration = $0 ? 0.60 : nil })) {
                                SliderRow(tr("복원 강도"), value: Binding(
                                    get: { viewModel.parameters.restoration ?? 0 },
                                    set: { viewModel.parameters.restoration = $0 }
                                ), defaultValue: 0.60)
                        }
                    }
                    }
                    if tab == .photo {
                    ScenePanel(vm: viewModel)
                    portraitCard
                    lensCard
                    photoCard
                    }
                    if tab == .artifacts {
                    DiagonalInspector(asset: viewModel.sourceAsset)
                    residualCard
                    periodicCard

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
                }
            }
            .formStyle(.grouped)

            Divider()

            // Footer Actions
            HStack(spacing: 10) {
                Button {
                    viewModel.resetParameters()
                } label: {
                    Label(tr("초기화"), systemImage: "arrow.counterclockwise")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.glass)

                Toggle(isOn: $viewModel.bypassAll) {
                    Text(tr("전체 바이패스"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .toggleStyle(.button)
                .buttonStyle(.glass)

                Spacer()

                Button {
                    viewModel.exportCurrentImagePanel()
                } label: {
                    Label(tr("내보내기"), systemImage: "square.and.arrow.up")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.glassProminent)
                .disabled(viewModel.sourceAsset == nil || viewModel.isProcessing)
            }
            .controlSize(.large)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .sheet(isPresented: $viewModel.showSavePresetAlert) {
            savePresetSheet
        }
    }

    // MARK: - Presets Header

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(tr("모델 / 목적별 프리셋"), systemImage: "slider.horizontal.below.square.filled.and.square")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.primary)
                Spacer()
                Button {
                    viewModel.showSavePresetAlert = true
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 13))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
                .help(tr("현재 설정을 사용자 프리셋으로 저장"))
            }

            Menu {
                Section(tr("생성 모델별")) {
                    ForEach(viewModel.builtInPresets.filter { $0.category == .model }) { preset in
                        Button {
                            viewModel.applyPreset(preset)
                        } label: {
                            Text(tr(preset.name))
                        }
                    }
                }
                Section(tr("목적별")) {
                    ForEach(viewModel.builtInPresets.filter { $0.category == .workflow }) { preset in
                        Button {
                            viewModel.applyPreset(preset)
                        } label: {
                            Text(tr(preset.name))
                        }
                    }
                }
                if !viewModel.customPresets.isEmpty {
                    Section(tr("사용자 프리셋")) {
                        ForEach(viewModel.customPresets) { preset in
                            Button {
                                viewModel.applyPreset(preset)
                            } label: {
                                Text(tr(preset.name))
                            }
                        }
                    }
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selectedPreset.map { tr($0.name) } ?? tr("사용자 맞춤 설정"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(selectedPreset.map { tr($0.subtitle) } ?? tr("슬라이더가 수동 조정되었습니다"))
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
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .menuStyle(.borderlessButton)

            if let selected = selectedPreset, !selected.isBuiltIn {
                HStack {
                    Spacer()
                    Button(role: .destructive) {
                        viewModel.deleteCustomPreset(selected)
                    } label: {
                        Label(tr("이 커스텀 프리셋 삭제"), systemImage: "trash")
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

    // MARK: - Whole-Image Repeating Pattern Removal

    private var residualCard: some View {
        let enabled = Binding<Bool>(
            get: { viewModel.parameters.residualStrength != nil },
            set: { viewModel.parameters.residualStrength = $0 ? 1 : nil }
        )
        let strength = Binding<Float>(
            get: { viewModel.parameters.residualStrength ?? 1 },
            set: { viewModel.parameters.residualStrength = $0 }
        )
        return stageCard(
            title: tr("미세 잔차 제거"),
            subtitle: tr("여러 영역에서 공통으로 나타나는 미세 잔차 완화"),
            icon: "waveform.path", accent: .teal,
            timingMs: viewModel.timings.residualMs, isEnabled: enabled
        ) {
            SliderRow(tr("제거 강도"), value: strength, in: 0...1, defaultValue: 1)
        }
    }

    private var periodicCard: some View {
        let settings = Binding<PeriodicPatternSettings>(
            get: { viewModel.parameters.periodic ?? PeriodicPatternSettings(enabled: false) },
            set: { viewModel.parameters.periodic = $0 }
        )
        let report = viewModel.periodicReport
        return stageCard(
            title: tr("반복 패턴 제거"),
            subtitle: tr("사진마다 반복 주기와 방향을 자동 감지해 완화"),
            icon: "square.grid.3x3.square",
            accent: .indigo,
            timingMs: viewModel.timings.periodicMs,
            isEnabled: settings.enabled
        ) {
            SliderRow(tr("제거 강도"), value: settings.strength, in: 0...1, defaultValue: 1.0)
            SliderRow(tr("감지 민감도"), value: settings.sensitivity, in: 0...1, defaultValue: 0.5)
            Toggle(tr("색 패턴도 제거"), isOn: settings.includeChroma)
            if let report {
                if report.peaks.isEmpty {
                    Hint(tr("반복 패턴을 찾지 못했습니다."))
                } else {
                    let periods = report.peaks.prefix(4).map { String(format: "%.1f px (%.0f°)", $0.period, atan2($0.fy, $0.fx) * 180 / .pi) }.joined(separator: ", ")
                    Hint(tr("패턴 {0}개 감지 · 주기 {1}", "\(report.peaks.count)", periods))
                }
            }
            Hint(tr("여러 영역에서 반복되는 무늬를 줄입니다. 직물의 결까지 약해지면 감지 민감도를 낮추세요."))
        }
    }

    private var checkerboardCard: some View {
        stageCard(
            title: tr("Checkerboard 제거"),
            subtitle: tr("2D FFT 적응형 노치 · 업샘플링 격자 제거"),
            icon: "grid",
            accent: .purple,
            timingMs: viewModel.timings.checkerboardMs,
            isEnabled: $viewModel.parameters.checkerboard.enabled
        ) {
            SliderRow(
                tr("제거 강도 (Notch Strength)"),
                value: $viewModel.parameters.checkerboard.strength,
                in: 0...1,
                defaultValue: 0.72,
                accentColor: .purple
            )
            SliderRow(
                tr("피크 감지 민감도"),
                value: $viewModel.parameters.checkerboard.sensitivity,
                in: 0...1,
                defaultValue: 0.55,
                accentColor: .purple
            )

            DisclosureGroup(tr("세부 설정"), isExpanded: $expandCheckerboardExpert) {
                VStack(spacing: 8) {
                    SliderRow(
                        tr("노치 반경 (Sigma)"),
                        value: $viewModel.parameters.checkerboard.notchRadius,
                        in: 1.0...5.5,
                        defaultValue: 2.4,
                        format: .pixels,
                        accentColor: .purple
                    )
                    SliderRow(
                        tr("저주파 원본 구조 보호"),
                        value: $viewModel.parameters.checkerboard.lowFreqProtection,
                        in: 0.08...0.32,
                        defaultValue: 0.14,
                        accentColor: .purple
                    )
                    Toggle(tr("크로마(Cb/Cr) 컬러 체커보드 포함"), isOn: $viewModel.parameters.checkerboard.includeChroma)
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
            title: tr("VAE 아티팩트 제거"),
            subtitle: tr("8×8 잠재블록 · 색번짐 프린징 · 미세 뭉개짐"),
            icon: "square.grid.3x3",
            accent: Theme.accent,
            timingMs: viewModel.timings.vaeMs,
            isEnabled: $viewModel.parameters.vae.enabled
        ) {
            SliderRow(
                tr("전체 VAE 보정 강도"),
                value: $viewModel.parameters.vae.strength,
                in: 0...1,
                defaultValue: 0.60,
                accentColor: Theme.accent
            )
            SliderRow(
                tr("8×8 잠재 격자 디블로킹"),
                value: $viewModel.parameters.vae.deblock8x8,
                in: 0...1,
                defaultValue: 0.65,
                accentColor: Theme.accent
            )
            SliderRow(
                tr("윤곽 색수차 / 프린징 억제"),
                value: $viewModel.parameters.vae.chromaFringe,
                in: 0...1,
                defaultValue: 0.70,
                accentColor: Theme.accent
            )

            DisclosureGroup(tr("세부 설정"), isExpanded: $expandVAEExpert) {
                VStack(spacing: 8) {
                    SliderRow(
                        tr("VAE 미세 웜(Squiggle) 정돈"),
                        value: $viewModel.parameters.vae.microSquiggle,
                        in: 0...1,
                        defaultValue: 0.45,
                        accentColor: Theme.accent
                    )
                    Toggle(tr("8×8 격자 위치 자동 감지"), isOn: Binding(
                        get: { viewModel.parameters.vae.automaticGrid ?? false },
                        set: { viewModel.parameters.vae.automaticGrid = $0 }
                    ))
                    .help(tr("감지가 불확실한 축은 아래 수동 값을 사용합니다."))
                    HStack(spacing: 12) {
                        Stepper(
                            tr("격자 위상 X: {0}", "\(viewModel.parameters.vae.gridPhaseX)"),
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
                    .help(tr("크롭된 AI 이미지에서 8×8 VAE 격자 경계가 밀렸을 때 오프셋을 맞춥니다."))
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
            title: tr("AI Grain 제거"),
            subtitle: tr("크로마 색얼룩 제거 · GPU 패치 NLM 디노이즈"),
            icon: "aqi.medium",
            accent: .green,
            timingMs: viewModel.timings.aiGrainMs,
            isEnabled: $viewModel.parameters.aiGrain.enabled
        ) {
            SliderRow(
                tr("AI 그레인 제거 강도"),
                value: $viewModel.parameters.aiGrain.strength,
                in: 0...1,
                defaultValue: 0.55,
                accentColor: .green
            )
            SliderRow(
                tr("컬러 스페클(Chroma) 억제"),
                value: $viewModel.parameters.aiGrain.chromaDenoise,
                in: 0...1,
                defaultValue: 0.80,
                accentColor: .green
            )
            SliderRow(
                tr("휘도(Luma) 모래 질감 제거"),
                value: $viewModel.parameters.aiGrain.lumaDenoise,
                in: 0...1,
                defaultValue: 0.50,
                accentColor: .green
            )

            DisclosureGroup(tr("세부 설정"), isExpanded: $expandGrainExpert) {
                VStack(spacing: 8) {
                    SliderRow(
                        tr("암부(Shadow) 노이즈 집중 부스트"),
                        value: $viewModel.parameters.aiGrain.shadowBoost,
                        in: 0...1.5,
                        defaultValue: 0.65,
                        format: .decimal(2),
                        accentColor: .green
                    )
                    SliderRow(
                        tr("자연 질감(피부/직물) 보존"),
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
            title: tr("High-Frequency 아티팩트 제거"),
            subtitle: tr("구조 텐서 기반 고주파 노이즈 & CFG 링잉 억제"),
            icon: "waveform",
            accent: .orange,
            timingMs: viewModel.timings.highFreqMs,
            isEnabled: $viewModel.parameters.highFrequency.enabled
        ) {
            SliderRow(
                tr("고주파 피즈(Fizz) 억제"),
                value: $viewModel.parameters.highFrequency.strength,
                in: 0...1,
                defaultValue: 0.50,
                accentColor: .orange
            )
            SliderRow(
                tr("안티 링잉 (CFG 과샤프닝 할로)"),
                value: $viewModel.parameters.highFrequency.deringStrength,
                in: 0...1,
                defaultValue: 0.55,
                accentColor: .orange
            )

            DisclosureGroup(tr("세부 설정"), isExpanded: $expandHFExpert) {
                VStack(spacing: 8) {
                    SliderRow(
                        tr("윤곽/머리카락 방향성 보호"),
                        value: $viewModel.parameters.highFrequency.edgeProtection,
                        in: 0...1,
                        defaultValue: 0.80,
                        accentColor: .orange
                    )
                    SliderRow(
                        tr("초고주파(1-2px) 집중도"),
                        value: $viewModel.parameters.highFrequency.fineScaleFocus,
                        in: 0...1,
                        defaultValue: 0.65,
                        accentColor: .orange
                    )
                    SliderRow(
                        tr("자연 선명도(Coherent Clarity) 복원"),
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
        Section {
            DisclosureGroup(isExpanded: $expandCoreML) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Toggle(tr("CoreML 모델 활성화"), isOn: $viewModel.parameters.coreML.enabled)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                        Button(tr("모델 선택...")) {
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
                        Text(tr("선택 사항: Apple Neural Engine에서 실행되는 이미지 복원용 .mlpackage / .mlmodelc 모델을 연결할 수 있습니다."))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }

                    SliderRow(
                        tr("CoreML 블렌드 강도"),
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
                    Text(tr("CoreML 뉴럴 리파이너 (선택)"))
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.primary)
                    Spacer()
                    if viewModel.timings.coreMLMs > 0 {
                        Text(String(format: "%.0f ms", viewModel.timings.coreMLMs))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.pink)
                    }
                }
            }
        }
    }

    // MARK: - Reusable Stage Card Chrome

    private func stageCard<Content: View>(
        title: String,
        subtitle: String,
        icon: String,
        accent: Color,
        timingMs: Double,
        isEnabled: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        SectionCard(title: title, subtitle: subtitle, icon: icon, accent: accent,
                    badge: timingMs > 0.1 ? String(format: "%.0fms", timingMs) : nil,
                    isOn: isEnabled, dimmed: viewModel.bypassAll, content: content)
    }

    // MARK: - Save Custom Preset Modal Sheet

    private var savePresetSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("새 커스텀 프리셋 저장"))
                .font(.headline)

            TextField(tr("프리셋 이름 (예: My Flux Portrait)"), text: $viewModel.newPresetName)
                .textFieldStyle(.roundedBorder)

            TextField(tr("설명 (선택)"), text: $viewModel.newPresetSubtitle)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button(tr("취소")) {
                    viewModel.showSavePresetAlert = false
                }
                .keyboardShortcut(.cancelAction)

                Button(tr("저장")) {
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
