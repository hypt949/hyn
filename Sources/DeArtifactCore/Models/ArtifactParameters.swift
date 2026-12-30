import Foundation

public struct PhotoSettings: Codable, Equatable, Sendable {
    public var enabled = true
    public var spots: Float = 0.65
    public var bands: Float = 0.45
    public var blotches: Float = 0.55
    public var grain: Float = 0
    public init() {}
}

/// Complete configuration for the 4-stage AI artifact removal pipeline plus optional CoreML pass.
public struct ArtifactParameters: Codable, Equatable, Sendable {
    public var checkerboard: CheckerboardSettings
    public var vae: VAESettings
    public var aiGrain: AIGrainSettings
    public var highFrequency: HighFrequencySettings
    public var restoration: Float?
    public var scene: SceneSettings?
    public var portrait: PortraitSettings?
    public var lens: LensSettings?
    public var photo: PhotoSettings?
    /// Whole-image repeating pattern removal; nil (older files) means off.
    public var periodic: PeriodicPatternSettings?
    public var diagonalGrid: Bool?
    public var residualStrength: Float?
    public var coreML: CoreMLSettings

    public init(
        checkerboard: CheckerboardSettings = .init(),
        vae: VAESettings = .init(),
        aiGrain: AIGrainSettings = .init(),
        highFrequency: HighFrequencySettings = .init(),
        coreML: CoreMLSettings = .init()
    ) {
        self.checkerboard = checkerboard
        self.vae = vae
        self.aiGrain = aiGrain
        self.highFrequency = highFrequency
        self.coreML = coreML
    }

    public static let `default` = ArtifactParameters()

    public static let bypass = ArtifactParameters(
        checkerboard: .init(enabled: false),
        vae: .init(enabled: false),
        aiGrain: .init(enabled: false),
        highFrequency: .init(enabled: false),
        coreML: .init(enabled: false)
    )
}

// MARK: - Whole-Image Periodic Pattern Removal

public struct PeriodicPatternSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// How far each line is pulled down toward its background (0 ... 1).
    public var strength: Float
    /// 0 finds only obvious patterns; 1 also finds faint ones (with more risk of touching real texture).
    public var sensitivity: Float
    /// Also look for and remove colour (Cb/Cr) patterns.
    public var includeChroma: Bool

    public init(enabled: Bool = true, strength: Float = 1.0, sensitivity: Float = 0.5, includeChroma: Bool = true) {
        self.enabled = enabled
        self.strength = strength
        self.sensitivity = sensitivity
        self.includeChroma = includeChroma
    }
}

// MARK: - Stage 1: Checkerboard Artifacts (2D FFT Adaptive Notch)

public struct CheckerboardSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Master notch attenuation strength (0.0 ... 1.0)
    public var strength: Float
    /// Peak detection sensitivity (0.0 = conservative, 1.0 = aggressive)
    public var sensitivity: Float
    /// Gaussian notch radius in FFT bins (1.0 ... 6.0)
    public var notchRadius: Float
    /// Also run 2D FFT notch filtering on Cb/Cr chroma channels (helps colored checkerboard grids)
    public var includeChroma: Bool
    /// Protect low-frequency natural structures inside this normalized radius (0.08 ... 0.35)
    public var lowFreqProtection: Float

    public init(
        enabled: Bool = true,
        strength: Float = 0.72,
        sensitivity: Float = 0.55,
        notchRadius: Float = 2.4,
        includeChroma: Bool = true,
        lowFreqProtection: Float = 0.14
    ) {
        self.enabled = enabled
        self.strength = strength
        self.sensitivity = sensitivity
        self.notchRadius = notchRadius
        self.includeChroma = includeChroma
        self.lowFreqProtection = lowFreqProtection
    }
}

// MARK: - Stage 2: VAE Artifacts (8x8 Deblock + Chroma Fringe + Guided Micro-Smooth)

public struct VAESettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Master VAE cleanup multiplier (0.0 ... 1.0)
    public var strength: Float
    /// 8x8 latent block seam deblocking intensity (0.0 ... 1.0)
    public var deblock8x8: Float
    /// Edge-guided purple/green chromatic fringe suppression (0.0 ... 1.0)
    public var chromaFringe: Float
    /// Guided filter micro-squiggle / VAE "worm" smoothing (0.0 ... 1.0)
    public var microSquiggle: Float
    /// Optional 8x8 grid phase offset X/Y (0...7) for cropped AI outputs
    public var automaticGrid: Bool? = true
    public var gridPhaseX: Int
    public var gridPhaseY: Int

    public init(
        enabled: Bool = true,
        strength: Float = 0.60,
        deblock8x8: Float = 0.65,
        chromaFringe: Float = 0.70,
        microSquiggle: Float = 0.45,
        gridPhaseX: Int = 0,
        gridPhaseY: Int = 0
    ) {
        self.enabled = enabled
        self.strength = strength
        self.deblock8x8 = deblock8x8
        self.chromaFringe = chromaFringe
        self.microSquiggle = microSquiggle
        self.gridPhaseX = gridPhaseX
        self.gridPhaseY = gridPhaseY
    }
}

// MARK: - Stage 3: AI Grain (Luma-Guided Chroma Bilateral + Fast GPU Patch NLM)

public struct AIGrainSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Master AI grain removal strength (0.0 ... 1.0)
    public var strength: Float
    /// Chromatic speckle removal (purple/green diffusion noise in shadows & skin) (0.0 ... 1.0)
    public var chromaDenoise: Float
    /// Luminance patch NLM smoothing intensity (0.0 ... 1.0)
    public var lumaDenoise: Float
    /// Extra denoising weight in darker tones where diffusion grain clusters (0.0 ... 1.5)
    public var shadowBoost: Float
    /// Organic micro-texture retention to prevent plastic/waxy skin (0.0 ... 0.5)
    public var textureRetention: Float

    public init(
        enabled: Bool = true,
        strength: Float = 0.55,
        chromaDenoise: Float = 0.80,
        lumaDenoise: Float = 0.50,
        shadowBoost: Float = 0.65,
        textureRetention: Float = 0.18
    ) {
        self.enabled = enabled
        self.strength = strength
        self.chromaDenoise = chromaDenoise
        self.lumaDenoise = lumaDenoise
        self.shadowBoost = shadowBoost
        self.textureRetention = textureRetention
    }
}

// MARK: - Stage 4: High-Frequency Artifacts & Ringing (Structure-Tensor Coherence)

public struct HighFrequencySettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Master high-frequency fizz/crunch suppression (0.0 ... 1.0)
    public var strength: Float
    /// CFG overshoot / halo anti-ringing clamp (0.0 ... 1.0)
    public var deringStrength: Float
    /// Structure-tensor directional edge protection (hair, text, eyelashes) (0.0 ... 1.0)
    public var edgeProtection: Float
    /// Balance toward finest 1-2px band (1.0 = ultra-fine only, 0.0 = also soften 2-4px crunch)
    public var fineScaleFocus: Float
    /// Coherent mid-frequency natural clarity restore (0.0 ... 1.0)
    public var detailRestore: Float

    public init(
        enabled: Bool = true,
        strength: Float = 0.50,
        deringStrength: Float = 0.55,
        edgeProtection: Float = 0.80,
        fineScaleFocus: Float = 0.65,
        detailRestore: Float = 0.22
    ) {
        self.enabled = enabled
        self.strength = strength
        self.deringStrength = deringStrength
        self.edgeProtection = edgeProtection
        self.fineScaleFocus = fineScaleFocus
        self.detailRestore = detailRestore
    }
}

// MARK: - Stage 5 (Optional): CoreML Neural Refiner Slot

public struct CoreMLSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Path to user-supplied `.mlpackage` or `.mlmodelc` image-to-image CoreML model
    public var modelPath: String?
    /// Blend opacity with DSP output (0.0 ... 1.0)
    public var blend: Float

    public init(
        enabled: Bool = false,
        modelPath: String? = nil,
        blend: Float = 0.65
    ) {
        self.enabled = enabled
        self.modelPath = modelPath
        self.blend = blend
    }
}
