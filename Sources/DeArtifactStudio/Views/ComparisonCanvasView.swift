import AppKit
import CoreGraphics
import DeArtifactCore
import SwiftUI
import UniformTypeIdentifiers

/// Main interactive studio canvas supporting Split Curtain, Side-by-Side, Difference Heatmap, Zoom/Pan, and Drag & Drop.
public struct ComparisonCanvasView: View {
    @ObservedObject var viewModel: StudioViewModel

    @State private var pointer: CGPoint?
    @State private var keyMonitor: Any?
    @State private var isDropTargeted = false
    @State private var dragStartPan: CGSize?
    @State private var pinchStartScale: CGFloat?

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack {
            // Pro darkroom background
            Theme.canvas
                .ignoresSafeArea()

            if let original = viewModel.previewSourceImage {
                let processed = viewModel.processedImage ?? original
                ZStack {
                    switch viewModel.isHoldingOriginal ? .split : viewModel.comparisonMode {
                    case .split:
                        splitCurtainView(original: original, processed: processed)
                    case .sideBySide:
                        sideBySideView(original: original, processed: processed)
                    case .diffMap:
                        diffHeatmapView(original: original, heatmap: viewModel.diffHeatmapImage ?? processed)
                    }

                    // Floating HUD bar at bottom
                    VStack {
                        Spacer()
                        bottomHUD(original: original)
                            .padding(.bottom, 14)
                    }
                }
            } else {
                emptyDropZone
            }

            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                    .background(Theme.accent.opacity(0.08).clipShape(RoundedRectangle(cornerRadius: 14)))
                    .padding(14)
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.down.doc.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(Theme.accent)
                            Text(tr("이미지 또는 폴더를 놓아 바로 분석/보정하기"))
                                .font(.headline)
                                .foregroundStyle(.primary)
                        }
                        .padding(20)
                        .glassEffect(.regular, in: .rect(cornerRadius: 16))
                    }
            }
        }
        .onAppear {
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
                guard event.keyCode == 42 || event.charactersIgnoringModifiers == "\\" else { return event }
                if event.type == .keyUp && viewModel.isHoldingOriginal {
                    viewModel.isHoldingOriginal = false
                    return nil
                }
                guard event.type == .keyDown, event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty,
                      NSApp.keyWindow?.sheetParent == nil, !(NSApp.keyWindow?.firstResponder is NSTextView),
                      viewModel.previewSourceImage != nil else { return event }
                viewModel.isHoldingOriginal = true
                return nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            viewModel.isHoldingOriginal = false
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            viewModel.isHoldingOriginal = false
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    // MARK: - Split Curtain Comparison

    private func splitCurtainView(original: CGImage, processed: CGImage) -> some View {
        GeometryReader { geo in
            let containerSize = geo.size
            let fitted = aspectFitSize(
                imageSize: CGSize(width: original.width, height: original.height),
                in: CGSize(width: max(1, containerSize.width - 40), height: max(1, containerSize.height - 64))
            )
            let renderW = fitted.width * viewModel.zoomScale
            let renderH = fitted.height * viewModel.zoomScale

            ZStack {
                // Base layer: After (Cleaned) — or Original while holding compare button
                let rightImage = viewModel.isHoldingOriginal ? original : processed
                Image(decorative: rightImage, scale: 1.0)
                    .resizable()
                    .interpolation(viewModel.zoomScale >= 2.0 ? .none : .high)
                    .frame(width: renderW, height: renderH)
                    .offset(viewModel.panOffset)

                // Top clipped layer: Before (Original) on the left of the split curtain
                if !viewModel.isHoldingOriginal && !viewModel.editingPatch {
                    Image(decorative: original, scale: 1.0)
                        .resizable()
                        .interpolation(viewModel.zoomScale >= 2.0 ? .none : .high)
                        .frame(width: renderW, height: renderH)
                        .offset(viewModel.panOffset)
                        .curtainClip(container: containerSize, split: viewModel.splitPosition)
                }

                // Curtain divider line + draggable thumb
                if !viewModel.isHoldingOriginal && !viewModel.editingPatch {
                    let dividerX = containerSize.width * viewModel.splitPosition
                    ZStack {
                        Rectangle()
                            .fill(Color.white.opacity(0.85))
                            .frame(width: 1.5, height: containerSize.height)
                            .shadow(color: .black.opacity(0.7), radius: 3)

                        Circle()
                            .fill(.ultraThickMaterial)
                            .frame(width: 34, height: 34)
                            .overlay(
                                Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5)
                            )
                            .overlay(
                                Image(systemName: "arrow.left.and.right")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.primary)
                            )
                            .shadow(color: .black.opacity(0.45), radius: 6)
                    }
                    .frame(width: 44, height: containerSize.height)
                    .contentShape(Rectangle())
                    .position(x: dividerX, y: containerSize.height / 2)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let ratio = value.location.x / max(1, containerSize.width)
                                viewModel.splitPosition = min(max(ratio, 0.02), 0.98)
                            }
                    )
                    .onHover { hovering in
                        if hovering {
                            NSCursor.resizeLeftRight.set()
                        } else {
                            NSCursor.arrow.set()
                        }
                    }
                }

                // Top Corner Badges
                VStack {
                    HStack {
                        pillBadge(viewModel.isHoldingOriginal ? tr("ORIGINAL (홀드 비교)") : (viewModel.editingPatch ? tr("부분 수정") : tr("BEFORE · 원본")), color: .orange)
                        Spacer()
                        if !viewModel.isHoldingOriginal && !viewModel.editingPatch {
                            pillBadge(viewModel.bypassAll ? tr("BYPASS · 바이패스") : tr("AFTER · 아티팩트 제거"), color: Theme.accent)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
                    Spacer()
                }
            }
            .frame(width: containerSize.width, height: containerSize.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(panGesture, including: viewModel.editingPatch ? .subviews : .all)
            .overlay {
                if viewModel.editingPatch && !viewModel.isHoldingOriginal {
                    patchOverlay(containerSize, CGSize(width: renderW, height: renderH))
                }
            }
            .simultaneousGesture(magnificationGesture)
        }
    }

    private func patchOverlay(_ container: CGSize, _ rendered: CGSize) -> some View {
        let origin = CGPoint(x: (container.width-rendered.width)/2 + viewModel.panOffset.width,
                             y: (container.height-rendered.height)/2 + viewModel.panOffset.height)
        let diameter = 2 * CGFloat(viewModel.patchRadius) * min(rendered.width,rendered.height)
        func normalized(_ p: CGPoint) -> SIMD2<Float>? {
            guard CGRect(origin: origin,size: rendered).contains(p) else { return nil }
            return SIMD2(Float((p.x-origin.x)/rendered.width),Float((p.y-origin.y)/rendered.height))
        }
        return Color.clear.contentShape(Rectangle())
            .overlay {
                if let pointer {
                    Ellipse().stroke(.white,lineWidth: 1.5).shadow(radius: 2)
                        .frame(width: diameter,height: diameter * CGFloat(viewModel.patchAspect))
                        .rotationEffect(.degrees(Double(viewModel.patchAngle))).position(pointer).allowsHitTesting(false)
                }
            }
            .onContinuousHover { phase in
                if case .active(let point) = phase { pointer = point } else { pointer = nil }
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { pointer = $0.location }.onEnded { v in
                guard !viewModel.bypassAll, viewModel.patches.count < 120,
                      let from = normalized(v.startLocation), let to = normalized(v.location) else { return }
                var patch = LocalPatch(mode: viewModel.patchMode, from: from, to: to,
                                       radius: viewModel.patchRadius, strength: viewModel.patchStrength)
                patch.rotation = viewModel.patchAngle
                patch.aspect = viewModel.patchAspect
                patch.mirror = viewModel.mirrorPatch
                patch.scale = viewModel.patchScale
                viewModel.patches.append(patch)
            })
    }

    // MARK: - Side-by-Side Synchronized View

    private func sideBySideView(original: CGImage, processed: CGImage) -> some View {
        HStack(spacing: 2) {
            singlePane(image: original, label: tr("BEFORE · 원본"), accent: .orange)
            Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1)
            singlePane(image: processed, label: tr("AFTER · 보정 결과"), accent: Theme.accent)
        }
        .gesture(panGesture)
        .simultaneousGesture(magnificationGesture)
    }

    private func singlePane(image: CGImage, label: String, accent: Color) -> some View {
        GeometryReader { geo in
            let fitted = aspectFitSize(
                imageSize: CGSize(width: image.width, height: image.height),
                in: CGSize(width: max(1, geo.size.width - 24), height: max(1, geo.size.height - 60))
            )
            ZStack {
                Image(decorative: image, scale: 1.0)
                    .resizable()
                    .interpolation(viewModel.zoomScale >= 2.0 ? .none : .high)
                    .frame(width: fitted.width * viewModel.zoomScale, height: fitted.height * viewModel.zoomScale)
                    .offset(viewModel.panOffset)

                VStack {
                    HStack {
                        pillBadge(label, color: accent)
                        Spacer()
                    }
                    .padding(12)
                    Spacer()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    // MARK: - Diagnostic Difference Heatmap View

    private func diffHeatmapView(original: CGImage, heatmap: CGImage) -> some View {
        GeometryReader { geo in
            let fitted = aspectFitSize(
                imageSize: CGSize(width: original.width, height: original.height),
                in: CGSize(width: max(1, geo.size.width - 40), height: max(1, geo.size.height - 80))
            )
            ZStack {
                Image(decorative: heatmap, scale: 1.0)
                    .resizable()
                    .interpolation(viewModel.zoomScale >= 2.0 ? .none : .high)
                    .frame(width: fitted.width * viewModel.zoomScale, height: fitted.height * viewModel.zoomScale)
                    .offset(viewModel.panOffset)

                VStack {
                    HStack {
                        pillBadge(tr("DIFF HEATMAP · 제거된 아티팩트 시각화 ({0}× 증폭)", "\(Int(viewModel.diffAmplification))"), color: .pink)
                        Spacer()
                        HStack(spacing: 8) {
                            Text(tr("증폭"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            Slider(value: $viewModel.diffAmplification, in: 2...24, step: 1)
                                .frame(width: 110)
                                .controlSize(.small)
                                .tint(.pink)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .glassCapsule()
                    }
                    .padding(14)
                    Spacer()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(panGesture)
            .simultaneousGesture(magnificationGesture)
        }
    }

    // MARK: - Empty State Welcome & Drop Zone

    private var emptyDropZone: some View {
        ContentUnavailableView {
            Label(tr("이미지 없음"), systemImage: "photo.on.rectangle.angled")
        } description: {
            Text(tr("이미지를 이 창으로 끌어오거나 열어서 아티팩트를 정리하세요."))
        } actions: {
            Button(tr("열기…")) { viewModel.openImagePanel() }
                .buttonStyle(.borderedProminent)
            Button(tr("테스트 패턴 열기")) { viewModel.loadSyntheticDemoImage() }
        }
    }

    private func featureChip(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.stroke))
    }

    // MARK: - Bottom Telemetry HUD

    private func bottomHUD(original: CGImage) -> some View {
        HStack(spacing: 12) {
            if let asset = viewModel.sourceAsset {
                Text("\(asset.image.width)×\(asset.image.height)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
            }

            Divider().frame(height: 12)

            Label(viewModel.gpuDeviceName, systemImage: "cpu")
                .font(.system(size: 11))
                .foregroundStyle(Theme.accent.opacity(0.95))

            Divider().frame(height: 12)

            if viewModel.isProcessing {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text(tr("렌더링 중..."))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(String(format: "%.0f ms", viewModel.timings.totalMs))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.green.opacity(0.9))
            }

            if let tag = viewModel.sourceAsset?.detectedAIWorkflowTag {
                Divider().frame(height: 12)
                Label(tag, systemImage: "doc.text.magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(tag)
            }

            Divider().frame(height: 12)

            // Hold-to-compare original button
            Text(tr("원본 홀드"))
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .glassEffect(viewModel.isHoldingOriginal ? .regular.tint(.orange).interactive() : .regular.interactive(), in: .capsule)
                .foregroundStyle(.primary)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in viewModel.isHoldingOriginal = true }
                        .onEnded { _ in viewModel.isHoldingOriginal = false }
                )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .glassCapsule()
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }

    private func pillBadge(_ text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassCapsule()
    }

    // MARK: - Gestures & Drop Handling

    private var panGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                guard viewModel.zoomScale > 1.01 else { return }
                if dragStartPan == nil { dragStartPan = viewModel.panOffset }
                let start = dragStartPan ?? .zero
                viewModel.panOffset = CGSize(
                    width: start.width + value.translation.width,
                    height: start.height + value.translation.height
                )
            }
            .onEnded { _ in
                dragStartPan = nil
            }
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { val in
                if pinchStartScale == nil { pinchStartScale = viewModel.zoomScale }
                let base = pinchStartScale ?? 1.0
                viewModel.zoomScale = min(max(base * val, 0.25), 8.0)
            }
            .onEnded { _ in
                pinchStartScale = nil
                if viewModel.zoomScale <= 1.0 {
                    withAnimation(.easeOut(duration: 0.15)) { viewModel.panOffset = .zero }
                }
            }
    }

    private func aspectFitSize(imageSize: CGSize, in bounds: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0 else { return bounds }
        let ratio = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        return CGSize(width: imageSize.width * ratio, height: imageSize.height * ratio)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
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
            if !urls.isEmpty {
                viewModel.handleDroppedURLs(urls)
            }
        }
        return !providers.isEmpty
    }
}

extension View {
    /// Keeps the part of the view left of the split curtain.
    func curtainClip(container: CGSize, split: CGFloat) -> some View {
        // The image can be narrower or wider than the container, so give the
        // mask the container's bounds: its leading edge then matches the divider's.
        frame(width: container.width, height: container.height)
        .mask(alignment: .leading) {
            Rectangle()
                .frame(width: max(0, container.width * split))
        }
    }
}

private extension Color {
    static let amberAccent = Color(red: 1.0, green: 0.76, blue: 0.28)
}
