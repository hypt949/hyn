import DeArtifactCore
import SwiftUI

/// Root studio layout combining the Comparison Canvas, dockable 2D FFT Inspector, Right Control Sidebar, and macOS Toolbar.
public struct ContentView: View {
    @ObservedObject var viewModel: StudioViewModel

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        HSplitView {
            // Left / Center: Comparison Canvas + Optional Bottom 2D FFT Inspector
            VStack(spacing: 0) {
                ComparisonCanvasView(viewModel: viewModel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if viewModel.showFFTInspector {
                    FFTInspectorView(viewModel: viewModel)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)

            // Right: Artifact Controls & Presets Sidebar
            ControlSidebarView(viewModel: viewModel)
                .frame(minWidth: 320, idealWidth: 345, maxWidth: 420)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    viewModel.openImagePanel()
                } label: {
                    Label("열기", systemImage: "folder")
                }
                .help("이미지 또는 폴더 열기 (⌘O)")

                Button {
                    viewModel.loadSyntheticDemoImage()
                } label: {
                    Label("데모", systemImage: "wand.and.stars")
                }
                .help("내장 AI 아티팩트 테스트 이미지 불러오기")

                Button {
                    viewModel.showBatchSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.stack.3d.up")
                        Text(viewModel.batchItems.isEmpty ? "배치 큐" : "배치 (\(viewModel.batchItems.count))")
                    }
                }
                .help("다중 이미지 / 폴더 일괄 처리 큐 열기 (⌘B)")
            }

            ToolbarItemGroup(placement: .principal) {
                Picker("보기 모드", selection: $viewModel.comparisonMode) {
                    ForEach(ComparisonMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.systemImage)
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 270)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                // Zoom Quick Controls
                Menu {
                    Button("창에 맞추기 (Fit)") { viewModel.setZoom(1.0) }
                    Button("100%") { viewModel.setZoom(1.5) }
                    Button("200% (픽셀 확대)") { viewModel.setZoom(2.5) }
                    Button("400% (아티팩트 정밀 검사)") { viewModel.setZoom(4.0) }
                } label: {
                    Text("\(Int(round(viewModel.zoomScale * 100)))%")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .frame(width: 46)
                }
                .help("캔버스 확대/축소")

                Toggle(isOn: $viewModel.fullResPreview) {
                    Label("1:1 원본 미리보기", systemImage: "viewfinder")
                }
                .toggleStyle(.button)
                .help("켜면 축소 없이 원본 해상도로 실시간 미리보기를 렌더링합니다")

                Toggle(isOn: $viewModel.showFFTInspector.animation(.easeInOut(duration: 0.18))) {
                    Label("FFT 스펙트럼", systemImage: "waveform.and.magnifyingglass")
                }
                .toggleStyle(.button)
                .help("2D FFT 주파수 스펙트럼 인스펙터 열기/닫기 (⌘F)")
            }
        }
        .sheet(isPresented: $viewModel.showBatchSheet) {
            BatchQueueView(viewModel: viewModel)
        }
        .alert(
            "알림",
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )
        ) {
            Button("확인", role: .cancel) { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .preferredColorScheme(.dark)
        .frame(minWidth: 980, minHeight: 660)
    }
}
