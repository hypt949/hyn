import DeArtifactCore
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

    /// Files opened from Finder ("Open With", dropping on the Dock icon) or `open -a`.
    /// URLs that arrive before the window is ready wait until it sets the handler.
    var openHandler: (([URL]) -> Void)? {
        didSet {
            if let openHandler, !pendingURLs.isEmpty { openHandler(pendingURLs); pendingURLs = [] }
        }
    }
    private var pendingURLs: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        if let openHandler { openHandler(urls) } else { pendingURLs += urls }
    }
}

@main
struct DeArtifactStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = StudioViewModel()
    @AppStorage(AppLanguage.defaultsKey) private var language = AppLanguage.current.rawValue

    var body: some Scene {
        WindowGroup("DeArtifact Studio") {
            ContentView(viewModel: viewModel)
                .onAppear {
                    appDelegate.openHandler = { [viewModel] urls in viewModel.handleDroppedURLs(urls) }
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1320, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(tr("이미지 / 폴더 열기...")) {
                    viewModel.openImagePanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button(tr("테스트 패턴 열기")) {
                    viewModel.loadSyntheticDemoImage()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Divider()

                Button(tr("클린 이미지 내보내기...")) {
                    viewModel.exportCurrentImagePanel()
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(viewModel.sourceAsset == nil)

                Button(tr("배치 처리 큐 열기...")) {
                    viewModel.showBatchSheet = true
                }
                .keyboardShortcut("b", modifiers: .command)
            }

            CommandMenu(tr("언어")) {
                Picker(tr("언어"), selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
            }

            CommandMenu(tr("보기 & 비교")) {
                Button(tr("2D FFT 스펙트럼 토글")) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        viewModel.showFFTInspector.toggle()
                    }
                }
                .keyboardShortcut("f", modifiers: .command)

                Button(tr("전체 바이패스 토글")) {
                    viewModel.bypassAll.toggle()
                }
                .keyboardShortcut("\\", modifiers: [.command])

                Divider()

                Button(tr("확대 (+)")) {
                    viewModel.setZoom(viewModel.zoomScale * 1.35)
                }
                .keyboardShortcut("+", modifiers: .command)

                Button(tr("축소 (-)")) {
                    viewModel.setZoom(viewModel.zoomScale / 1.35)
                }
                .keyboardShortcut("-", modifiers: .command)

                Button(tr("창에 맞추기 (100%)")) {
                    viewModel.setZoom(1.0)
                }
                .keyboardShortcut("0", modifiers: .command)
            }
        }
    }
}
