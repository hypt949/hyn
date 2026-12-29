import DeArtifactCore
import SwiftUI

/// Root studio layout combining the Comparison Canvas, dockable 2D FFT Inspector, Right Control Sidebar, and macOS Toolbar.
public struct ContentView: View {
    @ObservedObject var viewModel: StudioViewModel
    @AppStorage(AppLanguage.defaultsKey) private var language = AppLanguage.current.rawValue

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        HSplitView {
            // Left / Center: Comparison Canvas + Optional Bottom 2D FFT Inspector
            VSplitView {
                ComparisonCanvasView(viewModel: viewModel)
                    .frame(maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)

                if viewModel.showFFTInspector && viewModel.sourceAsset != nil {
                    FFTInspectorView(viewModel: viewModel)
                        .frame(minHeight: 150, idealHeight: 300, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)

            // Right: Artifact Controls & Presets Sidebar
            ControlSidebarView(viewModel: viewModel)
                .frame(minWidth: 340, idealWidth: 380, maxWidth: 460)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    viewModel.openImagePanel()
                } label: {
                    Label(tr("열기"), systemImage: "folder")
                }
                .help(tr("이미지 또는 폴더 열기 (⌘O)"))

                Button {
                    viewModel.showBatchSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.stack.3d.up")
                        Text(viewModel.batchItems.isEmpty ? tr("배치 큐") : tr("배치 ({0})", "\(viewModel.batchItems.count)"))
                    }
                }
                .help(tr("다중 이미지 / 폴더 일괄 처리 큐 열기 (⌘B)"))
            }

            ToolbarItemGroup(placement: .principal) {
                GlassTabs(items: ComparisonMode.allCases, selection: $viewModel.comparisonMode) { tr($0.rawValue) }
                    .frame(width: 330)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                // Zoom Quick Controls
                Menu {
                    Button(tr("창에 맞추기 (Fit)")) { viewModel.setZoom(1.0) }
                    Button("100%") { viewModel.setZoom(1.5) }
                    Button(tr("200% (픽셀 확대)")) { viewModel.setZoom(2.5) }
                    Button(tr("400% (아티팩트 정밀 검사)")) { viewModel.setZoom(4.0) }
                } label: {
                    Text("\(Int(round(viewModel.zoomScale * 100)))%")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .frame(width: 46)
                }
                .help(tr("캔버스 확대/축소"))

                Toggle(isOn: $viewModel.fullResPreview) {
                    Label(tr("1:1 원본 미리보기"), systemImage: "viewfinder")
                }
                .toggleStyle(.button)
                .help(tr("켜면 축소 없이 원본 해상도로 실시간 미리보기를 렌더링합니다"))
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItemGroup(placement: .primaryAction) {

                Menu {
                    Picker(tr("언어"), selection: $language) {
                        ForEach(AppLanguage.allCases) { Text($0.displayName).tag($0.rawValue) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label(tr("언어"), systemImage: "globe")
                }
                .help(tr("언어"))

                Toggle(isOn: $viewModel.showFFTInspector.animation(.easeInOut(duration: 0.18))) {
                    Label(tr("FFT 스펙트럼"), systemImage: "waveform.and.magnifyingglass")
                }
                .toggleStyle(.button)
                .help(tr("2D FFT 주파수 스펙트럼 인스펙터 열기/닫기 (⌘F)"))
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.exportCurrentImagePanel()
                } label: {
                    Label(tr("내보내기"), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.glassProminent)
                .disabled(viewModel.sourceAsset == nil)
                .help(tr("클린 이미지 내보내기..."))
            }
        }
        .sheet(isPresented: $viewModel.showBatchSheet) {
            BatchQueueView(viewModel: viewModel)
        }
        .alert(
            tr("알림"),
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )
        ) {
            Button(tr("확인"), role: .cancel) { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .id(language)
        .frame(minWidth: 980, minHeight: 660)
    }
}
