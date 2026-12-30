import Foundation

/// Named parameter preset tailored for popular AI image generators or user workflows.
public struct ArtifactPreset: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var subtitle: String
    public var category: Category
    public var isBuiltIn: Bool
    public var parameters: ArtifactParameters

    public enum Category: String, Codable, CaseIterable, Sendable {
        case model = "생성 모델"
        case workflow = "목적별"
        case custom = "사용자 프리셋"
    }

    public init(
        id: UUID = UUID(),
        name: String,
        subtitle: String,
        category: Category,
        isBuiltIn: Bool = false,
        parameters: ArtifactParameters
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.category = category
        self.isBuiltIn = isBuiltIn
        self.parameters = parameters
    }

    // MARK: - Built-in Model-Specific Presets

    public static let restorePreset = ArtifactPreset(
        id: UUID(uuidString: "37D8DFFC-3F54-4C36-9374-8AD26917AA4F")!,
        name: "True Detail · 원본 결 유지",
        subtitle: "Real-ESRGAN 원본 해상도 복원 · 합성 질감 없음",
        category: .workflow, isBuiltIn: true,
        parameters: {
            var p = ArtifactParameters.bypass
            p.restoration = 0.60
            p.aiGrain = .init(strength: 0.72, chromaDenoise: 0.95, lumaDenoise: 0.35, shadowBoost: 0.25, textureRetention: 0.55)
            p.checkerboard = .init(strength: 0.28, sensitivity: 0.22)
            p.vae = .init(strength: 0.26, deblock8x8: 0.52, chromaFringe: 0.3, microSquiggle: 0)
            return p
        }()
    )

    public static let builtInPresets: [ArtifactPreset] = (NativeRestore.installed ? [restorePreset] : []) + [
        ArtifactPreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            name: "Balanced Clean",
            subtitle: "범용 균형 프리셋 (디테일 유지 + 4대 아티팩트 표준 제거)",
            category: .workflow,
            isBuiltIn: true,
            parameters: .default
        ),
        ArtifactPreset(
            id: UUID(uuidString: "95C4EF91-7982-450A-BBE6-267DE9EA96E8")!,
            name: "Residual Clean",
            subtitle: "여러 영역에서 공통으로 나타나는 미세 잔차 완화",
            category: .workflow, isBuiltIn: true,
            parameters: {
                var p = ArtifactParameters.bypass
                p.residualStrength = 1
                p.diagonalGrid = true
                p.periodic = .init(enabled: false)
                return p
            }()
        ),
        ArtifactPreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!,
            name: "Adaptive FFT",
            subtitle: "사진마다 반복 주기와 방향을 자동 감지해 완화",
            category: .workflow, isBuiltIn: true,
            parameters: {
                var p = ArtifactParameters.bypass
                p.periodic = .init()
                return p
            }()
        ),
        ArtifactPreset(
            id: UUID(uuidString: "7F6D4182-ACB6-49DB-82DC-F4F456AC6FE9")!,
            name: "Scene Repair · 정밀 보정",
            subtitle: "반복 무늬·눈·인물 경계·명암 보정",
            category: .workflow, isBuiltIn: true,
            parameters: {
                var p = ArtifactParameters.default
                p.scene = SceneSettings()
                p.photo = PhotoSettings()
                p.portrait = PortraitSettings()
                p.aiGrain.textureRetention = 0.62
                return p
            }()
        ),
        ArtifactPreset(
            id: UUID(uuidString: "793582C1-931F-4F39-B90F-5BDDD71BD86E")!,
            name: "Portrait Lens · 인물 사진",
            subtitle: "얼굴 피부 결과 머리카락 복원 · 표준 렌즈",
            category: .workflow, isBuiltIn: true,
            parameters: {
                var p = ArtifactParameters.default
                p.photo = PhotoSettings()
                p.portrait = PortraitSettings()
                p.lens = LensSettings()
                p.aiGrain.textureRetention = 0.6
                p.highFrequency.detailRestore = 0.1
                return p
            }()
        ),
        ArtifactPreset(
            id: UUID(uuidString: "AE521F1C-348D-439D-874B-656C3A06B498")!,
            name: "Natural Photo · 자연스러운 사진",
            subtitle: "작은 네모·색 얼룩·그라데이션 띠 완화",
            category: .workflow, isBuiltIn: true,
            parameters: {
                var p = ArtifactParameters.default
                p.photo = PhotoSettings()
                p.aiGrain.textureRetention = 0.48
                p.highFrequency.detailRestore = 0.12
                return p
            }()
        ),
        ArtifactPreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000008")!,
            name: "GPT Image",
            subtitle: "과한 매끈함·윤곽 샤프닝 헤일로·평면의 미세 색얼룩 완화",
            category: .model,
            isBuiltIn: true,
            parameters: ArtifactParameters(
                checkerboard: .init(enabled: true, strength: 0.30, sensitivity: 0.35, notchRadius: 2.0, includeChroma: false, lowFreqProtection: 0.20),
                vae: .init(enabled: true, strength: 0.30, deblock8x8: 0.25, chromaFringe: 0.45, microSquiggle: 0.30),
                aiGrain: .init(enabled: true, strength: 0.45, chromaDenoise: 0.70, lumaDenoise: 0.30, shadowBoost: 0.45, textureRetention: 0.45),
                highFrequency: .init(enabled: true, strength: 0.55, deringStrength: 0.70, edgeProtection: 0.88, fineScaleFocus: 0.55, detailRestore: 0.32)
            )
        ),
        ArtifactPreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000009")!,
            name: "Nano Banana (Gemini)",
            subtitle: "사진형 결과의 압축 블록·암부 색노이즈·미세 격자 정리, 질감은 유지",
            category: .model,
            isBuiltIn: true,
            parameters: ArtifactParameters(
                checkerboard: .init(enabled: true, strength: 0.40, sensitivity: 0.42, notchRadius: 2.2, includeChroma: true, lowFreqProtection: 0.18),
                vae: .init(enabled: true, strength: 0.38, deblock8x8: 0.45, chromaFringe: 0.50, microSquiggle: 0.32),
                aiGrain: .init(enabled: true, strength: 0.52, chromaDenoise: 0.80, lumaDenoise: 0.36, shadowBoost: 0.68, textureRetention: 0.40),
                highFrequency: .init(enabled: true, strength: 0.45, deringStrength: 0.50, edgeProtection: 0.88, fineScaleFocus: 0.62, detailRestore: 0.28)
            )
        ),
        ArtifactPreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!,
            name: "Seedream",
            subtitle: "고해상도 출력의 타일 경계 격자·과샤프닝·글자 주변 링잉 억제",
            category: .model,
            isBuiltIn: true,
            parameters: ArtifactParameters(
                checkerboard: .init(enabled: true, strength: 0.60, sensitivity: 0.55, notchRadius: 2.5, includeChroma: false, lowFreqProtection: 0.15),
                vae: .init(enabled: true, strength: 0.45, deblock8x8: 0.50, chromaFringe: 0.55, microSquiggle: 0.40),
                aiGrain: .init(enabled: true, strength: 0.50, chromaDenoise: 0.72, lumaDenoise: 0.42, shadowBoost: 0.55, textureRetention: 0.30),
                highFrequency: .init(enabled: true, strength: 0.65, deringStrength: 0.80, edgeProtection: 0.86, fineScaleFocus: 0.66, detailRestore: 0.22)
            )
        ),
        ArtifactPreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            name: "FLUX.2 / FLUX 3",
            subtitle: "FLUX 계열의 미세 모래 질감·고주파 샤프닝·약한 VAE 패턴 제거",
            category: .model,
            isBuiltIn: true,
            parameters: ArtifactParameters(
                checkerboard: .init(enabled: true, strength: 0.55, sensitivity: 0.50, notchRadius: 2.2, includeChroma: false, lowFreqProtection: 0.16),
                vae: .init(enabled: true, strength: 0.48, deblock8x8: 0.50, chromaFringe: 0.55, microSquiggle: 0.50),
                aiGrain: .init(enabled: true, strength: 0.68, chromaDenoise: 0.72, lumaDenoise: 0.62, shadowBoost: 0.75, textureRetention: 0.22),
                highFrequency: .init(enabled: true, strength: 0.62, deringStrength: 0.50, edgeProtection: 0.84, fineScaleFocus: 0.75, detailRestore: 0.26)
            )
        ),
        ArtifactPreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
            name: "Midjourney V7 / V8",
            subtitle: "고주파 그릿(Grit)·과샤프닝 링잉 억제 및 자연스러운 필름 질감 보존",
            category: .model,
            isBuiltIn: true,
            parameters: ArtifactParameters(
                checkerboard: .init(enabled: true, strength: 0.45, sensitivity: 0.42, notchRadius: 2.0, includeChroma: false, lowFreqProtection: 0.18),
                vae: .init(enabled: true, strength: 0.40, deblock8x8: 0.35, chromaFringe: 0.65, microSquiggle: 0.35),
                aiGrain: .init(enabled: true, strength: 0.58, chromaDenoise: 0.78, lumaDenoise: 0.48, shadowBoost: 0.55, textureRetention: 0.28),
                highFrequency: .init(enabled: true, strength: 0.70, deringStrength: 0.72, edgeProtection: 0.86, fineScaleFocus: 0.68, detailRestore: 0.20)
            )
        ),
        ArtifactPreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!,
            name: "SDXL · Pony · Illustrious",
            subtitle: "강한 VAE 8×8 블록·보라/초록 색수차 프린징·체커보드·그림자 색노이즈 집중 제거",
            category: .model,
            isBuiltIn: true,
            parameters: ArtifactParameters(
                checkerboard: .init(enabled: true, strength: 0.85, sensitivity: 0.68, notchRadius: 2.8, includeChroma: true, lowFreqProtection: 0.13),
                vae: .init(enabled: true, strength: 0.82, deblock8x8: 0.85, chromaFringe: 0.88, microSquiggle: 0.62),
                aiGrain: .init(enabled: true, strength: 0.65, chromaDenoise: 0.90, lumaDenoise: 0.55, shadowBoost: 0.85, textureRetention: 0.14),
                highFrequency: .init(enabled: true, strength: 0.58, deringStrength: 0.68, edgeProtection: 0.78, fineScaleFocus: 0.60, detailRestore: 0.22)
            )
        ),
        ArtifactPreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000005")!,
            name: "Upscaler · Tiled VAE",
            subtitle: "업스케일러·타일 VAE에서 생기는 강한 체커보드 격자 & 고주파 크런치 제거",
            category: .model,
            isBuiltIn: true,
            parameters: ArtifactParameters(
                checkerboard: .init(enabled: true, strength: 0.95, sensitivity: 0.78, notchRadius: 3.2, includeChroma: true, lowFreqProtection: 0.12),
                vae: .init(enabled: true, strength: 0.72, deblock8x8: 0.80, chromaFringe: 0.75, microSquiggle: 0.55),
                aiGrain: .init(enabled: true, strength: 0.45, chromaDenoise: 0.68, lumaDenoise: 0.38, shadowBoost: 0.50, textureRetention: 0.18),
                highFrequency: .init(enabled: true, strength: 0.78, deringStrength: 0.82, edgeProtection: 0.82, fineScaleFocus: 0.72, detailRestore: 0.18)
            )
        ),
        ArtifactPreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000006")!,
            name: "Portrait / Skin Natural",
            subtitle: "인물 사진용 — 모공·머리카락 보호하면서 피부색 AI 노이즈·VAE 얼룩만 부드럽게 정돈",
            category: .workflow,
            isBuiltIn: true,
            parameters: ArtifactParameters(
                checkerboard: .init(enabled: true, strength: 0.60, sensitivity: 0.50, notchRadius: 2.2, includeChroma: true, lowFreqProtection: 0.18),
                vae: .init(enabled: true, strength: 0.55, deblock8x8: 0.55, chromaFringe: 0.72, microSquiggle: 0.48),
                aiGrain: .init(enabled: true, strength: 0.60, chromaDenoise: 0.88, lumaDenoise: 0.44, shadowBoost: 0.70, textureRetention: 0.32),
                highFrequency: .init(enabled: true, strength: 0.48, deringStrength: 0.55, edgeProtection: 0.90, fineScaleFocus: 0.78, detailRestore: 0.25)
            )
        ),
        ArtifactPreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000007")!,
            name: "Anime / Illustration",
            subtitle: "선화(Lineart) 링잉·색번짐·단색 면의 VAE 뭉개짐과 모기 노이즈 제거",
            category: .workflow,
            isBuiltIn: true,
            parameters: ArtifactParameters(
                checkerboard: .init(enabled: true, strength: 0.75, sensitivity: 0.60, notchRadius: 2.5, includeChroma: true, lowFreqProtection: 0.15),
                vae: .init(enabled: true, strength: 0.80, deblock8x8: 0.72, chromaFringe: 0.92, microSquiggle: 0.78),
                aiGrain: .init(enabled: true, strength: 0.68, chromaDenoise: 0.92, lumaDenoise: 0.64, shadowBoost: 0.45, textureRetention: 0.05),
                highFrequency: .init(enabled: true, strength: 0.65, deringStrength: 0.88, edgeProtection: 0.92, fineScaleFocus: 0.70, detailRestore: 0.30)
            )
        )
    ]
}

// MARK: - Persistent Custom Preset Store

public final class PresetStore {
    private let fileURL: URL

    public init(directory: URL? = nil) {
        let baseDir: URL
        if let directory {
            baseDir = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            baseDir = appSupport.appendingPathComponent("DeArtifactStudio", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.fileURL = baseDir.appendingPathComponent("custom_presets.json")
    }

    public func loadCustomPresets() -> [ArtifactPreset] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        return (try? decoder.decode([ArtifactPreset].self, from: data)) ?? []
    }

    public func saveCustomPresets(_ presets: [ArtifactPreset]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(presets.filter { !$0.isBuiltIn })
        try data.write(to: fileURL, options: .atomic)
    }
}
