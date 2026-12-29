import DeArtifactCore
import SwiftUI
import UniformTypeIdentifiers

/// Multi-file & folder Batch Processing Queue sheet with format, quality, suffix, and ComfyUI/EXIF metadata options.
public struct BatchQueueView: View {
    @ObservedObject var viewModel: StudioViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var isDropTargeted = false

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("배치(일괄) 처리 큐"))
                        .font(.system(size: 17, weight: .bold))
                    Text(tr("현재 설정된 4대 아티팩트 제거 파이프라인을 모든 이미지에 원본 해상도로 일괄 적용합니다."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(tr("닫기")) { dismiss() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(18)

            Divider()

            HStack(spacing: 0) {
                // Left: Queue List + Drop Area
                VStack(spacing: 0) {
                    HStack {
                        Button {
                            viewModel.addFilesToBatchPanel()
                        } label: {
                            Label(tr("파일 / 폴더 추가"), systemImage: "plus")
                        }
                        .controlSize(.small)
                        .disabled(viewModel.isBatchRunning)

                        Button {
                            viewModel.clearBatchQueue()
                        } label: {
                            Label(tr("목록 비우기"), systemImage: "trash")
                        }
                        .controlSize(.small)
                        .disabled(viewModel.isBatchRunning || viewModel.batchItems.isEmpty)

                        Spacer()

                        Text(tr("총 {0}개 파일", "\(viewModel.batchItems.count)"))
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)

                    Divider()

                    if viewModel.batchItems.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "photo.stack")
                                .font(.system(size: 34))
                                .foregroundStyle(.secondary)
                            Text(tr("여기에 이미지나 폴더를 드래그 앤 드롭하세요"))
                                .font(.system(size: 13, weight: .medium))
                            Text(tr("하위 폴더의 PNG · JPG · HEIC · TIFF 파일도 자동으로 수집됩니다."))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(isDropTargeted ? Theme.accent.opacity(0.1) : Color.clear)
                    } else {
                        List {
                            ForEach(viewModel.batchItems) { item in
                                batchRow(item)
                            }
                        }
                        .listStyle(.inset)
                    }
                }
                .frame(minWidth: 420)
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleBatchDrop(providers: providers)
                }

                Divider()

                // Right: Output Settings
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(tr("출력 설정"))
                            .font(.system(size: 13, weight: .bold))

                        VStack(alignment: .leading, spacing: 5) {
                            Text(tr("출력 폴더"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            HStack {
                                Text(viewModel.batchOutputDirectory?.path ?? tr("선택되지 않음"))
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

                                Button(tr("변경")) {
                                    viewModel.chooseBatchOutputFolder()
                                }
                                .controlSize(.small)
                                .disabled(viewModel.isBatchRunning)
                            }
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text(tr("파일 포맷"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $viewModel.exportSettings.format) {
                                ForEach(ExportFormat.allCases) { fmt in
                                    Text(fmt.rawValue).tag(fmt)
                                }
                            }
                            .pickerStyle(.segmented)
                            .disabled(viewModel.isBatchRunning)
                        }

                        if viewModel.exportSettings.format.supportsQuality {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(tr("압축 품질"))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(Int(viewModel.exportSettings.quality * 100))%")
                                        .font(.system(size: 11, design: .monospaced))
                                }
                                Slider(value: $viewModel.exportSettings.quality, in: 0.5...1.0)
                                    .controlSize(.small)
                                    .disabled(viewModel.isBatchRunning)
                            }
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text(tr("파일명 접미사"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            TextField("_clean", text: $viewModel.exportSettings.filenameSuffix)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .disabled(viewModel.isBatchRunning)
                        }

                        MetadataPicker(settings: $viewModel.exportSettings)
                            .disabled(viewModel.isBatchRunning)

                        Toggle(tr("동일 파일명 덮어쓰기"), isOn: $viewModel.exportSettings.overwriteExisting)
                            .font(.system(size: 11.5))
                            .toggleStyle(.checkbox)
                            .disabled(viewModel.isBatchRunning)

                        Spacer()

                        if viewModel.batchOutputDirectory != nil {
                            Button {
                                viewModel.revealBatchOutputInFinder()
                            } label: {
                                Label(tr("Finder에서 출력 폴더 열기"), systemImage: "folder")
                                    .frame(maxWidth: .infinity)
                            }
                            .controlSize(.regular)
                        }
                    }
                    .padding(16)
                }
                .frame(width: 280)
                .background(Theme.panel)
            }

            Divider()

            // Footer Progress & Start/Cancel
            HStack(spacing: 14) {
                if viewModel.isBatchRunning || viewModel.batchCompletedCount > 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(
                            value: Double(viewModel.batchCompletedCount),
                            total: Double(max(1, viewModel.batchItems.count))
                        )
                        .tint(Theme.accent)
                        Text(tr("진행률: {0} / {1}", "\(viewModel.batchCompletedCount)", "\(viewModel.batchItems.count)"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 320)
                }

                Spacer()

                if viewModel.isBatchRunning {
                    Button(role: .destructive) {
                        viewModel.cancelBatchProcessing()
                    } label: {
                        Label(tr("중단"), systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button {
                        viewModel.startBatchProcessing()
                    } label: {
                        Label(tr("일괄 처리 시작 ({0}개)", "\(viewModel.batchItems.count)"), systemImage: "play.fill")
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .disabled(viewModel.batchItems.isEmpty || viewModel.batchOutputDirectory == nil)
                }
            }
            .padding(14)
        }
        .frame(width: 740, height: 520)
    }

    private func batchRow(_ item: BatchItem) -> some View {
        HStack(spacing: 10) {
            statusIcon(item.status)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.filename)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if let w = item.pixelWidth, let h = item.pixelHeight {
                        Text("\(w)×\(h)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    if let peaks = item.detectedCheckerboardPeaks, peaks > 0 {
                        Text(tr("FFT 피크 {0}개 제거", "\(peaks)"))
                            .font(.system(size: 10))
                            .foregroundStyle(.purple)
                    }
                    if case .failed(let msg) = item.status {
                        Text(msg)
                            .font(.system(size: 10))
                            .foregroundStyle(.red)
                            .lineLimit(1)
                    }
                }
            }

            Spacer()

            if case .completed(let ms, _) = item.status {
                Text(String(format: "%.0f ms", ms))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.green)
            }

            if !viewModel.isBatchRunning {
                Button {
                    viewModel.removeBatchItem(item)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func statusIcon(_ status: BatchItem.Status) -> some View {
        switch status {
        case .queued:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .processing:
            ProgressView()
                .controlSize(.small)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        case .cancelled:
            Image(systemName: "minus.circle")
                .foregroundStyle(.orange)
        }
    }

    private func handleBatchDrop(providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    lock.lock(); urls.append(url); lock.unlock()
                } else if let url = item as? URL {
                    lock.lock(); urls.append(url); lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            let collected = ImageIOHelper.collectImageURLs(from: urls)
            viewModel.enqueueBatchURLs(collected)
        }
        return !providers.isEmpty
    }
}
