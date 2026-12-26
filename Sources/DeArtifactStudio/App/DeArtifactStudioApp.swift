import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure the app activates cleanly as a foreground GUI app even when launched via `swift run`
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct DeArtifactStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = StudioViewModel()

    var body: some Scene {
        WindowGroup("DeArtifact Studio") {
            ContentView(viewModel: viewModel)
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1320, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("이미지 / 폴더 열기...") {
                    viewModel.openImagePanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("내장 AI 아티팩트 데모 열기") {
                    viewModel.loadSyntheticDemoImage()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Divider()

                Button("클린 이미지 내보내기...") {
                    viewModel.exportCurrentImagePanel()
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(viewModel.sourceAsset == nil)

                Button("배치 처리 큐 열기...") {
                    viewModel.showBatchSheet = true
                }
                .keyboardShortcut("b", modifiers: .command)
            }

            CommandMenu("보기 & 비교") {
                Button("2D FFT 스펙트럼 토글") {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        viewModel.showFFTInspector.toggle()
                    }
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("전체 바이패스 토글") {
                    viewModel.bypassAll.toggle()
                }
                .keyboardShortcut("\\", modifiers: [.command])

                Divider()

                Button("확대 (+)") {
                    viewModel.setZoom(viewModel.zoomScale * 1.35)
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("축소 (-)") {
                    viewModel.setZoom(viewModel.zoomScale / 1.35)
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("창에 맞추기 (100%)") {
                    viewModel.setZoom(1.0)
                }
                .keyboardShortcut("0", modifiers: .command)
            }
        }
    }
}
