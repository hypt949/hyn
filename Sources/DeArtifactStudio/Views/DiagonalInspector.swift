import AppKit
import DeArtifactCore
import SwiftUI
import UniformTypeIdentifiers

struct DiagonalInspector: View {
    let asset: LoadedImageAsset?
    @State private var presented = false
    @State private var result: DiagonalMatcher.Result?
    @State private var message: String?
    @State private var original = false
    @State private var showMask = false

    var body: some View {
        Button {
            result = nil
            message = nil
            showMask = false
            original = false
            presented = true
        } label: {
            Label(tr("대각선 격자 검사"), systemImage: "square.grid.3x3")
        }
        .disabled(asset == nil)
        .sheet(isPresented: $presented) {
            if let asset {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(tr("대각선 격자 검사")).font(.title2.bold())
                        Spacer()
                        Button(tr("닫기")) { presented = false }.keyboardShortcut(.cancelAction)
                    }
                    Text(asset.url?.lastPathComponent ?? "Demo").foregroundStyle(.secondary)
                    if let r = result {
                        HStack(spacing: 18) {
                            sample(r.reference, tr("기준 무늬"))
                            sample(r.observed, tr(r.repeatCount > 0 ? "사진별 추정 무늬" : "후보 평균 · 증폭"))
                            VStack(alignment: .leading, spacing: 8) {
                                Text(tr(r.matched ? "반복 무늬 확인" : "일치 미확인 · 원본 유지")).bold()
                                if r.repeatCount > 0 && r.angle == 0 {
                                    Text(String(format:"%.1f × %.1f px",r.period,Double(asset.image.height)/Double(r.repeatCount)))
                                        .monospacedDigit()
                                } else if r.matched {
                                    Text(String(format:"%.2f px    %.1f°",r.period,r.angle))
                                        .monospacedDigit()
                                }
                                Text(tr("원본에서 격자만 보정합니다. 다른 편집은 포함하지 않습니다."))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if r.matched {
                            Picker("", selection: $showMask) {
                                Text(tr("비교")).tag(false)
                                Text(tr("패턴 지도 · 증폭")).tag(true)
                            }.pickerStyle(.segmented)
                            Image(decorative: showMask ? (r.mask ?? asset.image) : (original ? asset.image : r.output),scale:1)
                                .resizable().scaledToFit().frame(maxWidth:.infinity,maxHeight:320)
                            HStack {
                                Toggle(tr("원본"), isOn:$original).disabled(showMask)
                                Spacer()
                                Button(tr("보정본 저장") + " · PNG") { save(r.output, asset) }
                                    .buttonStyle(.borderedProminent)
                            }
                        }
                    } else if message == nil {
                        ProgressView().frame(maxWidth:.infinity,minHeight:120)
                    }
                    if let message { Text(message).textSelection(.enabled) }
                }
                .padding(24).frame(width:680)
                .task {
                    guard min(asset.image.width,asset.image.height) >= 256 else {
                        message = tr("짧은 변이 256px 이상인 사진을 선택하세요.")
                        return
                    }
                    do {
                        let value = try await Task.detached(priority:.userInitiated) {
                            try DiagonalMatcher.process(asset.image)
                        }.value
                        if !Task.isCancelled { result = value }
                    } catch { message = error.localizedDescription }
                }
            }
        }
    }

    private func sample(_ image: CGImage, _ title: String) -> some View {
        VStack {
            Image(decorative:image,scale:1).resizable().interpolation(.none).frame(width:138,height:138)
            Text(title).font(.caption)
        }
    }

    private func save(_ image: CGImage, _ asset: LoadedImageAsset) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = (asset.url?.deletingPathExtension().lastPathComponent ?? "image") + "_grid.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.resolvingSymlinksInPath() != asset.url?.resolvingSymlinksInPath() else {
            message = tr("다른 파일 이름을 선택하세요.")
            return
        }
        do {
            try ImageIOHelper.save(image:image,to:url,settings:ExportSettings(),sourceAsset:asset)
            message = url.lastPathComponent
        } catch { message = error.localizedDescription }
    }
}
