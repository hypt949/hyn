import AppKit
import CoreGraphics
import DeArtifactCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

public enum ComparisonMode: String, CaseIterable, Identifiable {
    case split = "분할 비교"
    case sideBySide = "나란히"
    case diffMap = "차이 히트맵"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .split: return "square.split.2x1"
        case .sideBySide: return "rectangle.split.2x1"
        case .diffMap: return "waveform.path.ecg.rectangle"
        }
    }
}

public enum FFTSpectrumMode: String, CaseIterable, Identifiable {
    case before = "원본 FFT"
    case after = "보정 후 FFT"
    case split = "분할 비교"

    public var id: String { rawValue }
}

private actor PreviewWorker {
    func render(_ coord: ProcessingCoordinator, _ image: CGImage, _ params: ArtifactParameters,
                _ inspect: Bool, _ diff: Bool, _ gain: Float, _ edits: [LocalPatch]) throws -> ProcessingResult {
        try Task.checkCancellation()
        return try coord.process(sourceImage: image, parameters: params, patches: edits, generateFFTInspection: inspect,
                                 generateDiffHeatmap: diff, diffAmplification: gain)
    }
}

@MainActor
public final class StudioViewModel: ObservableObject {
    // MARK: - Pipeline & Parameters
    @Published public var parameters: ArtifactParameters = ArtifactPreset.builtInPresets.first?.parameters ?? .default {
        didSet {
            if parameters != oldValue {
                scheduleLivePreview()
            }
        }
    }

    @Published public var bypassAll: Bool = false {
        didSet {
            if bypassAll != oldValue {
                scheduleLivePreview()
            }
        }
    }

    // MARK: - Presets
    @Published public var builtInPresets: [ArtifactPreset] = ArtifactPreset.builtInPresets
    @Published public var customPresets: [ArtifactPreset] = []
    @Published public var selectedPresetID: UUID? = ArtifactPreset.builtInPresets.first?.id

    // MARK: - Loaded Asset & Preview State
    @Published var editingPatch = false {
        didSet {
            if editingPatch {
                comparisonMode = .split
                bypassAll = false
            }
        }
    }
    @Published var patches: [LocalPatch] = [] {
        didSet { if patches != oldValue { scheduleLivePreview(immediate: true) } }
    }
    @Published var patchMode = LocalPatch.Mode.clone
    @Published var patchRadius: Float = 0.035
    @Published var mirrorPatch = false
    @Published var patchAngle: Float = 0
    @Published var patchAspect: Float = 1
    @Published var patchScale: Float = 1
    @Published var patchStrength: Float = 0.7
    @Published public var sourceAsset: LoadedImageAsset? {
        didSet {
            editingPatch = false
            patches = []
            processedImage = nil
            diffHeatmapImage = nil
        }
    }
    @Published public var previewSourceImage: CGImage?
    @Published public var processedImage: CGImage?
    @Published public var diffHeatmapImage: CGImage?
    @Published public var fftInspection: FFTInspectionData?
    @Published public var timings: PipelineTimings = .init()
    @Published var gridReport: GridReport?
    @Published public var periodicReport: PeriodicPatternReport?
    @Published public var isProcessing: Bool = false
    @Published public var fullResPreview: Bool = false {
        didSet {
            if fullResPreview != oldValue {
                rebuildPreviewSourceAndRender()
            }
        }
    }

    // MARK: - Viewer Controls
    @Published public var comparisonMode: ComparisonMode = .split {
        didSet {
            if comparisonMode != .split { editingPatch = false }
            if comparisonMode == .diffMap {
                scheduleLivePreview(immediate: true)
            }
        }
    }
    @Published public var splitPosition: CGFloat = 0.5
    @Published public var zoomScale: CGFloat = 1.0
    @Published public var panOffset: CGSize = .zero
    @Published public var isHoldingOriginal: Bool = false
    @Published public var diffAmplification: Float = 8.0 {
        didSet {
            if comparisonMode == .diffMap {
                scheduleLivePreview()
            }
        }
    }

    // MARK: - Inspector & Sheets
    @Published public var showFFTInspector: Bool = true { didSet { if showFFTInspector { scheduleLivePreview() } } }
    @Published public var fftSpectrumMode: FFTSpectrumMode = .split
    @Published public var showFFTPeakMarkers: Bool = true
    @Published public var showBatchSheet: Bool = false
    @Published public var showSavePresetAlert: Bool = false
    @Published public var newPresetName: String = ""
    @Published public var newPresetSubtitle: String = ""

    // MARK: - Batch Queue State
    @Published public var batchItems: [BatchItem] = []
    @Published public var exportSettings: ExportSettings = .init()
    @Published public var batchOutputDirectory: URL?
    @Published public var isBatchRunning: Bool = false
    @Published public var batchCompletedCount: Int = 0

    // MARK: - Engine Status & Alerts
    @Published public var gpuDeviceName: String = tr("초기화 중...")
    @Published public var statusMessage: String?
    @Published public var errorMessage: String?

    private var coordinator: ProcessingCoordinator?
    private let presetStore = PresetStore()
    private let worker = PreviewWorker()
    private var previewTask: Task<Void, Never>?
    private var batchTask: Task<Void, Never>?

    public var allPresets: [ArtifactPreset] {
        builtInPresets + customPresets
    }

    public init() {
        self.customPresets = presetStore.loadCustomPresets()
        do {
            let coord = try ProcessingCoordinator()
            self.coordinator = coord
            self.gpuDeviceName = coord.gpuDeviceName
        } catch {
            self.gpuDeviceName = tr("Metal 초기화 오류")
            self.errorMessage = error.localizedDescription
        }
    }

    // MARK: - Image Loading

    public func openImagePanel() {
        let panel = NSOpenPanel()
        panel.title = tr("AI 이미지 열기")
        panel.allowedContentTypes = [.image, .png, .jpeg, .tiff, .heic]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true

        if panel.runModal() == .OK {
            handleDroppedURLs(panel.urls)
        }
    }

    public func handleDroppedURLs(_ urls: [URL]) {
        let imageURLs = ImageIOHelper.collectImageURLs(from: urls)
        guard !imageURLs.isEmpty else {
            errorMessage = tr("지원하는 이미지 파일(PNG, JPG, HEIC, TIFF, WebP)을 찾지 못했습니다.")
            return
        }

        if imageURLs.count == 1 && !showBatchSheet {
            loadImage(from: imageURLs[0])
        } else {
            // Multiple images or folder dropped -> load first into editor AND populate batch queue
            if sourceAsset == nil, let first = imageURLs.first {
                loadImage(from: first)
            }
            enqueueBatchURLs(imageURLs)
            showBatchSheet = true
        }
    }

    public func loadImage(from url: URL) {
        do {
            let asset = try ImageIOHelper.load(from: url)
            self.sourceAsset = asset
            self.zoomScale = 1.0
            self.panOffset = .zero
            self.errorMessage = nil
            self.statusMessage = tr("{0} 로드됨 ({1}×{2})", "\(url.lastPathComponent)", "\(asset.image.width)", "\(asset.image.height)")
            rebuildPreviewSourceAndRender()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    public func loadSyntheticDemoImage() {
        let demo = ImageIOHelper.generateSyntheticAIArtifactDemo(size: 768)
        self.sourceAsset = demo
        self.zoomScale = 1.0
        self.panOffset = .zero
        self.errorMessage = nil
        self.statusMessage = tr("내장 AI 아티팩트 테스트 이미지 로드됨 (768×768)")
        rebuildPreviewSourceAndRender()
    }

    private func rebuildPreviewSourceAndRender() {
        guard let asset = sourceAsset else { return }
        if fullResPreview {
            previewSourceImage = asset.image
        } else {
            previewSourceImage = ImageIOHelper.resizeIfNeeded(asset.image, maxDimension: 1536)
        }
        scheduleLivePreview(immediate: true)
    }

    // MARK: - Real-Time Debounced Rendering

    public func scheduleLivePreview(immediate: Bool = false) {
        previewTask?.cancel()
        gridReport = nil
        guard let previewImg = previewSourceImage, let coord = coordinator else { return }

        let activeParams = bypassAll ? ArtifactParameters.bypass : parameters
        let needDiff = (comparisonMode == .diffMap)
        let needFFT = showFFTInspector
        let edits = bypassAll ? [] : patches
        let diffGain = diffAmplification

        previewTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 55_000_000) // 55ms debounce for silky slider drags
            }
            guard !Task.isCancelled else { return }

            await MainActor.run { self.isProcessing = true }

            let result: Result<ProcessingResult, Error>
            do {
                result = .success(try await worker.render(coord, previewImg, activeParams, needFFT, needDiff, diffGain, edits))
            } catch { result = .failure(error) }

            guard !Task.isCancelled else { return }

            switch result {
            case .success(let res):
                self.processedImage = res.outputImage
                self.diffHeatmapImage = res.diffHeatmapImage
                if let fft = res.fftInspection {
                    self.fftInspection = fft
                }
                self.timings = res.timings
                self.gridReport = res.gridReport
                self.periodicReport = res.periodicReport
                self.isProcessing = false
            case .failure(let err):
                self.errorMessage = err.localizedDescription
                self.isProcessing = false
            }
        }
    }

    // MARK: - Single Full-Resolution Export

    public func exportCurrentImagePanel() {
        guard let asset = sourceAsset, let coord = coordinator else { return }

        let panel = NSSavePanel()
        panel.title = tr("클린 이미지 내보내기 (원본 해상도)")
        let stem = asset.url?.deletingPathExtension().lastPathComponent ?? "deartifact_output"
        panel.nameFieldStringValue = "\(stem)\(exportSettings.filenameSuffix).\(exportSettings.format.fileExtension)"
        panel.allowedContentTypes = [UTType(exportSettings.format.utTypeIdentifier) ?? .png]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let destURL = panel.url else { return }

        let activeParams = bypassAll ? ArtifactParameters.bypass : parameters
        let edits = bypassAll ? [] : patches
        let settings = exportSettings
        isProcessing = true
        statusMessage = tr("원본 해상도({0}×{1}) 렌더링 및 저장 중...", "\(asset.image.width)", "\(asset.image.height)")

        Task.detached(priority: .userInitiated) {
            do {
                let res = try coord.process(
                    sourceImage: asset.image,
                    parameters: activeParams,
                    patches: edits,
                    generateFFTInspection: false,
                    generateDiffHeatmap: false
                )
                try ImageIOHelper.save(
                    image: res.outputImage,
                    to: destURL,
                    settings: settings,
                    sourceAsset: asset
                )
                await MainActor.run {
                    self.isProcessing = false
                    self.statusMessage = tr("저장 완료: {0} ({1} ms)", "\(destURL.lastPathComponent)", "\(Int(res.timings.totalMs))")
                }
            } catch {
                await MainActor.run {
                    self.isProcessing = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Presets Management

    public func applyPreset(_ preset: ArtifactPreset) {
        selectedPresetID = preset.id
        bypassAll = false
        // The whole-image pattern switch is the user's own choice; presets do not turn it off.
        let periodic = parameters.periodic
        parameters = preset.parameters
        if parameters.periodic == nil { parameters.periodic = periodic }
        statusMessage = tr("프리셋 적용: {0}", tr(preset.name))
    }

    public func saveCurrentAsCustomPreset() {
        let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let preset = ArtifactPreset(
            name: trimmed,
            subtitle: newPresetSubtitle.isEmpty ? tr("사용자 저장 프리셋") : newPresetSubtitle,
            category: .custom,
            isBuiltIn: false,
            parameters: parameters
        )
        customPresets.append(preset)
        selectedPresetID = preset.id
        try? presetStore.saveCustomPresets(customPresets)
        newPresetName = ""
        newPresetSubtitle = ""
        statusMessage = tr("커스텀 프리셋 저장됨: {0}", "\(preset.name)")
    }

    public func deleteCustomPreset(_ preset: ArtifactPreset) {
        guard !preset.isBuiltIn else { return }
        customPresets.removeAll { $0.id == preset.id }
        if selectedPresetID == preset.id {
            selectedPresetID = nil
        }
        try? presetStore.saveCustomPresets(customPresets)
    }

    public func resetParameters() {
        patches = []
        editingPatch = false
        bypassAll = false
        selectedPresetID = ArtifactPreset.builtInPresets.first?.id
        parameters = builtInPresets.first?.parameters ?? .default
    }

    // MARK: - CoreML Model Picker

    public func pickCoreMLModel() {
        let panel = NSOpenPanel()
        panel.title = tr("CoreML 디노이즈/복원 모델 선택 (.mlpackage / .mlmodelc)")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        if panel.runModal() == .OK, let url = panel.url {
            let ext = url.pathExtension.lowercased()
            if ext == "mlpackage" || ext == "mlmodelc" || ext == "mlmodel" {
                parameters.coreML.modelPath = url.path
                parameters.coreML.enabled = true
                statusMessage = tr("CoreML 모델 연결됨: {0}", "\(url.lastPathComponent)")
            } else {
                errorMessage = tr(".mlpackage 또는 .mlmodelc CoreML 모델을 선택해 주세요.")
            }
        }
    }

    // MARK: - Batch Queue Operations

    public func addFilesToBatchPanel() {
        let panel = NSOpenPanel()
        panel.title = tr("배치 처리할 이미지 또는 폴더 선택")
        panel.allowedContentTypes = [.image, .png, .jpeg, .tiff, .heic]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true

        if panel.runModal() == .OK {
            let urls = ImageIOHelper.collectImageURLs(from: panel.urls)
            enqueueBatchURLs(urls)
        }
    }

    public func enqueueBatchURLs(_ urls: [URL]) {
        let existingPaths = Set(batchItems.map { $0.inputURL.path })
        let fresh = urls.filter { !existingPaths.contains($0.path) }.map { BatchItem(inputURL: $0) }
        batchItems.append(contentsOf: fresh)
        if batchOutputDirectory == nil, let firstParent = urls.first?.deletingLastPathComponent() {
            batchOutputDirectory = firstParent.appendingPathComponent("DeArtifact_Output", isDirectory: true)
        }
    }

    public func chooseBatchOutputFolder() {
        let panel = NSOpenPanel()
        panel.title = tr("배치 출력 폴더 선택")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            batchOutputDirectory = url
        }
    }

    public func clearBatchQueue() {
        guard !isBatchRunning else { return }
        batchItems.removeAll()
        batchCompletedCount = 0
    }

    public func removeBatchItem(_ item: BatchItem) {
        guard !isBatchRunning else { return }
        batchItems.removeAll { $0.id == item.id }
    }

    public func startBatchProcessing() {
        guard !isBatchRunning, !batchItems.isEmpty, let coord = coordinator else { return }
        guard let outputDir = batchOutputDirectory else {
            errorMessage = tr("출력 폴더를 먼저 선택해 주세요.")
            return
        }

        do {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        } catch {
            errorMessage = tr("출력 폴더 생성 실패: {0}", "\(error.localizedDescription)")
            return
        }

        let activeParams = bypassAll ? ArtifactParameters.bypass : parameters
        let settings = exportSettings
        isBatchRunning = true
        batchCompletedCount = 0

        for idx in batchItems.indices {
            batchItems[idx].status = .queued
        }

        let itemSnapshots = batchItems
        batchTask = Task {
            for (index, item) in itemSnapshots.enumerated() {
                if Task.isCancelled {
                    self.batchItems[index].status = .cancelled
                    continue
                }

                self.batchItems[index].status = .processing

                let outcome: Result<(URL, Double, Int, Int, Int), Error> = await Task.detached(priority: .userInitiated) {
                    do {
                        let out = try coord.processBatchFile(
                            inputURL: item.inputURL,
                            outputDirectory: outputDir,
                            parameters: activeParams,
                            exportSettings: settings
                        )
                        return .success((out.outputURL, out.durationMs, out.width, out.height, out.peaks))
                    } catch {
                        return .failure(error)
                    }
                }.value

                switch outcome {
                case .success(let (outURL, ms, w, h, peaks)):
                    self.batchItems[index].status = .completed(durationMs: ms, outputURL: outURL)
                    self.batchItems[index].pixelWidth = w
                    self.batchItems[index].pixelHeight = h
                    self.batchItems[index].detectedCheckerboardPeaks = peaks
                case .failure(let err):
                    self.batchItems[index].status = .failed(err.localizedDescription)
                }
                self.batchCompletedCount = index + 1
            }

            self.isBatchRunning = false
            let outcome = Task.isCancelled ? tr("중단") : tr("완료")
            self.statusMessage = tr("배치 처리 {0} ({1}/{2})", "\(outcome)", "\(self.batchCompletedCount)", "\(self.batchItems.count)")
        }
    }

    public func cancelBatchProcessing() {
        // The file in flight cannot be interrupted. The batch task unlocks the
        // queue when it finishes, so item indices stay valid until then.
        batchTask?.cancel()
        statusMessage = tr("중단 중... 처리 중인 파일을 마치면 멈춥니다.")
    }

    public func revealBatchOutputInFinder() {
        guard let dir = batchOutputDirectory else { return }
        NSWorkspace.shared.open(dir)
    }

    // MARK: - Zoom Helpers

    public func setZoom(_ scale: CGFloat) {
        withAnimation(.easeOut(duration: 0.16)) {
            zoomScale = min(max(scale, 0.25), 8.0)
            if zoomScale <= 1.0 {
                panOffset = .zero
            }
        }
    }
}
