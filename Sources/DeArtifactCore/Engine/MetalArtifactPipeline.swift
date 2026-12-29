import CoreGraphics
import Foundation
import Metal

// MARK: - Swift-side Uniform Mirrors (1:1 byte layout with ArtifactKernels.metal)

private struct VAEDeblockUniforms {
    var strength: Float
    var threshold: Float
    var phaseX: Int32
    var phaseY: Int32
}

private struct VAEFringeUniforms {
    var strength: Float
    var edgeSensitivity: Float
    var chromaThreshold: Float
    var pad: Float = 0
}

private struct VAEGuidedUniforms {
    var strength: Float
    var epsilon: Float
    var radius: Int32
    var pad: Float = 0
}

private struct AIGrainChromaUniforms {
    var strength: Float
    var sigmaSpatial: Float
    var sigmaLuma: Float
    var radius: Int32
}

private struct AIGrainLumaUniforms {
    var strength: Float
    var filterH: Float
    var shadowBoost: Float
    var textureRetention: Float
}

private struct HighFreqUniforms {
    var strength: Float
    var deringStrength: Float
    var edgeProtection: Float
    var fineScaleWeight: Float
    var detailRestore: Float
    var pad0: Float = 0
    var pad1: Float = 0
    var pad2: Float = 0
}

private struct DiffMapUniforms {
    var amplification: Float
    var pad0: Float = 0
    var pad1: Float = 0
    var pad2: Float = 0
}

/// GPU Metal compute orchestrator for Stages 2 (VAE), 3 (AI Grain), 4 (High-Frequency & Ringing), and Diagnostic Diff Map.
public final class MetalArtifactPipeline: @unchecked Sendable {
    private let analysis = SceneAnalysis()
    public let context: MetalContext

    public struct GPUOutput: @unchecked Sendable {
        public let image: CGImage
        public let diffHeatmap: CGImage?
        public let vaeMs: Double
        public let aiGrainMs: Double
        public let highFreqMs: Double
    }

    public init(context: MetalContext) {
        self.context = context
    }

    public func process(
        originalImage: CGImage,
        stage1OutputImage: CGImage,
        parameters: ArtifactParameters,
        patches: [LocalPatch] = [],
        generateDiffHeatmap: Bool,
        diffAmplification: Float = 8.0
    ) throws -> GPUOutput {
        let width = stage1OutputImage.width
        let height = stage1OutputImage.height

        let vae = parameters.vae
        var px = vae.gridPhaseX, py = vae.gridPhaseY
        var inRGBA = try context.makeTexture(from: stage1OutputImage) { bytes in
            guard vae.automaticGrid == true, vae.enabled, vae.strength * vae.deblock8x8 > 0 else { return }
            px = GridPhase.detect(bytes, length: width, lines: height, step: 4, row: width * 4) ?? px
            py = GridPhase.detect(bytes, length: height, lines: width, step: width * 4, row: 4) ?? py
        }
        var outRGBA = try context.makeTexture(width: width, height: height, pixelFormat: .rgba8Unorm)

        // High-precision float16 ping-pong textures in BT.709 YCbCr space
        var srcYCC = try context.makeTexture(width: width, height: height, pixelFormat: .rgba16Float)
        var dstYCC = try context.makeTexture(width: width, height: height, pixelFormat: .rgba16Float)

        // Convert RGBA -> YCbCr
        try runPass { encoder in
            encoder.setTexture(inRGBA, index: 0)
            encoder.setTexture(srcYCC, index: 1)
            context.dispatch2D(encoder: encoder, pipeline: context.rgbaToYCbCr, width: width, height: height)
        }

        // MARK: Stage 2 — VAE Artifact Removal (8x8 Deblock + Chroma Fringe + Guided Micro-Squiggle)
        var vaeMs: Double = 0
        if parameters.vae.enabled && parameters.vae.strength > 0.001 {
            let t0 = CFAbsoluteTimeGetCurrent()
            let master = parameters.vae.strength

            // 2A. 8x8 Latent Block Deblocking (H + V)
            let deblockStr = min(1.0, master * parameters.vae.deblock8x8 * 1.15)
            if deblockStr > 0.005 {
                var u = VAEDeblockUniforms(
                    strength: deblockStr,
                    threshold: 0.08 + 0.10 * deblockStr,
                    phaseX: Int32(((px % 8) + 8) % 8),
                    phaseY: Int32(((py % 8) + 8) % 8)
                )
                try runPass { encoder in
                    encoder.setTexture(srcYCC, index: 0)
                    encoder.setTexture(dstYCC, index: 1)
                    encoder.setBytes(&u, length: MemoryLayout<VAEDeblockUniforms>.stride, index: 0)
                    context.dispatch2D(encoder: encoder, pipeline: context.vaeDeblockHorizontal, width: width, height: height)
                }
                swap(&srcYCC, &dstYCC)

                try runPass { encoder in
                    encoder.setTexture(srcYCC, index: 0)
                    encoder.setTexture(dstYCC, index: 1)
                    encoder.setBytes(&u, length: MemoryLayout<VAEDeblockUniforms>.stride, index: 0)
                    context.dispatch2D(encoder: encoder, pipeline: context.vaeDeblockVertical, width: width, height: height)
                }
                swap(&srcYCC, &dstYCC)
            }

            // 2B. Edge-Guided Chroma Fringe / Color-Bleed Suppression
            let fringeStr = min(1.0, master * parameters.vae.chromaFringe * 1.15)
            if fringeStr > 0.005 {
                var u = VAEFringeUniforms(
                    strength: fringeStr,
                    edgeSensitivity: 0.45 + 0.50 * fringeStr,
                    chromaThreshold: max(0.015, 0.075 - 0.045 * fringeStr)
                )
                try runPass { encoder in
                    encoder.setTexture(srcYCC, index: 0)
                    encoder.setTexture(dstYCC, index: 1)
                    encoder.setBytes(&u, length: MemoryLayout<VAEFringeUniforms>.stride, index: 0)
                    context.dispatch2D(encoder: encoder, pipeline: context.vaeChromaFringe, width: width, height: height)
                }
                swap(&srcYCC, &dstYCC)
            }

            // 2C. Guided Micro-Squiggle Smoothing (VAE "worms")
            let squiggleStr = min(1.0, master * parameters.vae.microSquiggle)
            if squiggleStr > 0.005 {
                var u = VAEGuidedUniforms(
                    strength: squiggleStr * 0.85,
                    epsilon: 0.0004 + 0.0038 * squiggleStr * squiggleStr,
                    radius: squiggleStr > 0.55 ? 3 : 2
                )
                try runPass { encoder in
                    encoder.setTexture(srcYCC, index: 0)
                    encoder.setTexture(dstYCC, index: 1)
                    encoder.setBytes(&u, length: MemoryLayout<VAEGuidedUniforms>.stride, index: 0)
                    context.dispatch2D(encoder: encoder, pipeline: context.vaeGuidedSmooth, width: width, height: height)
                }
                swap(&srcYCC, &dstYCC)
            }

            vaeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        }

        // MARK: Stage 3 — AI Grain Removal (Chroma Joint Bilateral + Luma Patch NLM)
        var aiGrainMs: Double = 0
        if parameters.aiGrain.enabled && parameters.aiGrain.strength > 0.001 {
            let t0 = CFAbsoluteTimeGetCurrent()
            let master = parameters.aiGrain.strength

            // 3A. Luma-Guided Chroma Bilateral (eliminates AI color speckle without bleeding edges)
            let chromaStr = min(1.0, master * parameters.aiGrain.chromaDenoise * 1.15)
            if chromaStr > 0.005 {
                let sigmaS: Float = 1.4 + 2.2 * chromaStr
                var u = AIGrainChromaUniforms(
                    strength: chromaStr,
                    sigmaSpatial: sigmaS,
                    sigmaLuma: 0.055 + 0.065 * chromaStr,
                    radius: Int32(min(5, max(2, Int(ceil(sigmaS * 1.6)))))
                )
                try runPass { encoder in
                    encoder.setTexture(srcYCC, index: 0)
                    encoder.setTexture(dstYCC, index: 1)
                    encoder.setBytes(&u, length: MemoryLayout<AIGrainChromaUniforms>.stride, index: 0)
                    context.dispatch2D(encoder: encoder, pipeline: context.aiGrainChromaBilateral, width: width, height: height)
                }
                swap(&srcYCC, &dstYCC)
            }

            // 3B. Luminance Patch Non-Local Means with Shadow Boost & Texture Retention
            let lumaStr = min(1.0, master * parameters.aiGrain.lumaDenoise * 1.15)
            if lumaStr > 0.005 {
                var u = AIGrainLumaUniforms(
                    strength: lumaStr,
                    filterH: 0.014 + 0.058 * lumaStr,
                    shadowBoost: parameters.aiGrain.shadowBoost,
                    textureRetention: parameters.aiGrain.textureRetention
                )
                try runPass { encoder in
                    encoder.setTexture(srcYCC, index: 0)
                    encoder.setTexture(dstYCC, index: 1)
                    encoder.setBytes(&u, length: MemoryLayout<AIGrainLumaUniforms>.stride, index: 0)
                    context.dispatch2D(encoder: encoder, pipeline: context.aiGrainLumaNLM, width: width, height: height)
                }
                swap(&srcYCC, &dstYCC)
            }

            aiGrainMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        }

        // MARK: Stage 4 — High-Frequency Artifact Suppression, Anti-Ringing & Coherent Detail Restore
        var highFreqMs: Double = 0
        if parameters.highFrequency.enabled &&
            (parameters.highFrequency.strength > 0.001 || parameters.highFrequency.deringStrength > 0.001) {
            let t0 = CFAbsoluteTimeGetCurrent()
            let tensorTex = try context.makeTexture(width: width, height: height, pixelFormat: .rgba16Float)

            try runPass { encoder in
                encoder.setTexture(srcYCC, index: 0)
                encoder.setTexture(tensorTex, index: 1)
                context.dispatch2D(encoder: encoder, pipeline: context.structureTensor, width: width, height: height)
            }

            var u = HighFreqUniforms(
                strength: parameters.highFrequency.strength,
                deringStrength: parameters.highFrequency.deringStrength,
                edgeProtection: parameters.highFrequency.edgeProtection,
                fineScaleWeight: parameters.highFrequency.fineScaleFocus,
                detailRestore: parameters.highFrequency.detailRestore
            )

            try runPass { encoder in
                encoder.setTexture(srcYCC, index: 0)
                encoder.setTexture(tensorTex, index: 1)
                encoder.setTexture(dstYCC, index: 2)
                encoder.setBytes(&u, length: MemoryLayout<HighFreqUniforms>.stride, index: 0)
                context.dispatch2D(encoder: encoder, pipeline: context.highFreqSuppress, width: width, height: height)
            }
            swap(&srcYCC, &dstYCC)

            highFreqMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        }

        if let photo = parameters.photo, photo.enabled {
            let start = CFAbsoluteTimeGetCurrent()
            var amount = SIMD4<Float>(photo.spots, photo.bands, photo.blotches, photo.grain)
            try runPass { encoder in
                encoder.setTexture(srcYCC, index: 0)
                encoder.setTexture(dstYCC, index: 1)
                encoder.setBytes(&amount, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                context.dispatch2D(encoder: encoder, pipeline: context.photoRepair, width: width, height: height)
            }
            swap(&srcYCC, &dstYCC)
            highFreqMs += (CFAbsoluteTimeGetCurrent() - start) * 1000
        }

        if let portrait = parameters.portrait, portrait.enabled,
           let clarity = portrait.clearSkin, clarity > 0 {
            let start = CFAbsoluteTimeGetCurrent()
            if let (protection, boxes) = try PortraitSettings.skinRegions(originalImage, context) {
                let person = try analysis.mask(originalImage, context)
                var controls = SIMD2<Float>(min(1, clarity), Float(boxes.count))
                try runPass { encoder in
                    encoder.setTexture(srcYCC, index: 0)
                    encoder.setTexture(dstYCC, index: 1)
                    encoder.setTexture(protection, index: 2)
                    encoder.setTexture(person, index: 3)
                    encoder.setBytes(&controls, length: 8, index: 0)
                    boxes.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
                    context.dispatch2D(encoder: encoder, pipeline: context.clearSkin, width: width, height: height)
                }
                swap(&srcYCC, &dstYCC)
            }
            highFreqMs += (CFAbsoluteTimeGetCurrent() - start) * 1000
        }

        if let portrait = parameters.portrait, portrait.enabled,
           portrait.pores > 0 || portrait.hair > 0 {
            let start = CFAbsoluteTimeGetCurrent()
            var faces = portrait.faceOnly ? try PortraitSettings.regions(originalImage) : []
            if !portrait.faceOnly || !faces.isEmpty {
                var u = SIMD4<Float>(portrait.pores, portrait.scale, portrait.hair,
                                     portrait.faceOnly ? Float(faces.count) : -1)
                if faces.isEmpty { faces.append(.zero) }
                let original = try context.makeTexture(from: originalImage)
                let mask = portrait.faceOnly ? try analysis.mask(originalImage, context) : original
                try runPass { encoder in
                    encoder.setTexture(srcYCC, index: 0)
                    encoder.setTexture(dstYCC, index: 1)
                    encoder.setTexture(original, index: 2)
                    encoder.setTexture(mask, index: 3)
                    encoder.setBytes(&u, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                    faces.withUnsafeBytes { bytes in
                        encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 1)
                    }
                    context.dispatch2D(encoder: encoder, pipeline: context.portraitDetail, width: width, height: height)
                }
                swap(&srcYCC, &dstYCC)
            }
            highFreqMs += (CFAbsoluteTimeGetCurrent() - start) * 1000
        }

        if let portrait = parameters.portrait, portrait.enabled, let lip = portrait.lips, lip.strength > 0 {
            let start = CFAbsoluteTimeGetCurrent()
            let mouths = try PortraitSettings.lipContours(originalImage)
            if !mouths.isEmpty {
                var settings = SIMD8<Float>(lip.strength, Float(mouths.count), lip.shape, lip.gloss,
                                            lip.folds, lip.saturation, lip.boundary, lip.grain)
                let buffer = mouths.flatMap { $0 }
                guard let data = buffer.withUnsafeBytes({ bytes in
                    context.device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count)
                }) else { throw MetalEngineError.imageConversionFailed }
                try runPass { encoder in
                    encoder.setTexture(srcYCC, index: 0)
                    encoder.setTexture(dstYCC, index: 1)
                    encoder.setBuffer(data, offset: 0, index: 0)
                    encoder.setBytes(&settings, length: MemoryLayout<SIMD8<Float>>.stride, index: 1)
                    context.dispatch2D(encoder: encoder, pipeline: context.lipDetail, width: width, height: height)
                }
                swap(&srcYCC, &dstYCC)
            }
            highFreqMs += (CFAbsoluteTimeGetCurrent() - start) * 1000
        }

        // Convert YCbCr -> RGBA8
        try runPass { encoder in
            encoder.setTexture(srcYCC, index: 0)
            encoder.setTexture(outRGBA, index: 1)
            context.dispatch2D(encoder: encoder, pipeline: context.yCbCrToRGBA, width: width, height: height)
        }

        if let s = parameters.scene, s.enabled {
            let start = CFAbsoluteTimeGetCurrent()
            if max(s.texture,s.echoes,s.flyaway,s.halo,s.iris,s.glint,s.lashes,s.shine,s.mouth) > 0 {
                let matte = max(s.flyaway,s.halo) > 0 ? try analysis.mask(originalImage, context) : outRGBA
                var eyes = [SIMD4<Float>]()
                if max(s.iris,s.lashes,s.glint,s.shine,s.mouth) > 0 {
                    eyes = try analysis.eyes(originalImage, texture: context.makeTexture(from: originalImage))
                }
                let controls = [SIMD4(s.texture,s.echoes,s.flyaway,s.halo),
                                SIMD4(s.iris,s.glint,s.lashes,Float(eyes.count/5)),
                                SIMD4(s.shine,s.mouth,0,0)]
                if eyes.isEmpty { eyes.append(.zero) }
                try runPass { enc in
                    enc.setTexture(outRGBA, index: 0)
                    enc.setTexture(inRGBA, index: 1)
                    enc.setTexture(matte, index: 2)
                    controls.withUnsafeBytes { enc.setBytes($0.baseAddress!, length: $0.count, index: 0) }
                    eyes.withUnsafeBytes { enc.setBytes($0.baseAddress!, length: $0.count, index: 1) }
                    context.dispatch2D(encoder: enc, pipeline: context.cleanDetails, width: width, height: height)
                }
                swap(&outRGBA,&inRGBA)
            }
            if max(s.tone,s.highlights,s.shadows,s.defocus,s.motion,s.contact,abs(s.vertical),abs(s.horizontal)) > 0 {
                let useDepth = s.defocus > 0 || s.contact > 0
                let depth = useDepth ? try analysis.depth(originalImage,context) : outRGBA
                let controls = [SIMD4(s.tone,s.highlights,s.shadows,s.defocus),
                                SIMD4(s.focus,s.focusBand,s.bokeh,s.motion),
                                SIMD4(s.angle * .pi / 180,s.vertical,s.horizontal,useDepth ? 1 : 0),
                                SIMD4(s.contact,s.direction * .pi / 180,0,0)]
                try runPass { enc in
                    enc.setTexture(outRGBA, index: 0)
                    enc.setTexture(inRGBA, index: 1)
                    enc.setTexture(depth, index: 2)
                    controls.withUnsafeBytes { enc.setBytes($0.baseAddress!, length: $0.count, index: 0) }
                    context.dispatch2D(encoder: enc, pipeline: context.sceneOptics, width: width, height: height)
                }
                swap(&outRGBA,&inRGBA)
            }
            highFreqMs += (CFAbsoluteTimeGetCurrent() - start) * 1000
        }

        if let lens = parameters.lens, lens.enabled {
            let start = CFAbsoluteTimeGetCurrent()
            var u = SIMD4<Float>(lens.distortion, lens.falloff, lens.aberration, lens.softness)
            try runPass { encoder in
                encoder.setTexture(outRGBA, index: 0)
                encoder.setTexture(inRGBA, index: 1)
                encoder.setBytes(&u, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                context.dispatch2D(encoder: encoder, pipeline: context.lensRender, width: width, height: height)
            }
            swap(&outRGBA,&inRGBA)
            highFreqMs += (CFAbsoluteTimeGetCurrent() - start) * 1000
        }

        if !patches.isEmpty {
            var edits = [SIMD4<Float>]()
            for patch in patches.prefix(120) {
                edits.append(SIMD4(patch.from.x,patch.from.y,patch.to.x,patch.to.y))
                let mode = LocalPatch.Mode.allCases.firstIndex(of: patch.mode)!
                edits.append(SIMD4(patch.radius,patch.strength,Float(mode),0))
                edits.append(SIMD4(patch.rotation * .pi / 180,patch.aspect,patch.scale,patch.mirror ? -1 : 1))
            }
            var count = UInt32(edits.count/3)
            try runPass { enc in
                enc.setTexture(outRGBA, index: 0)
                enc.setTexture(inRGBA, index: 1)
                guard let buffer = context.device.makeBuffer(bytes: edits, length: edits.count * MemoryLayout<SIMD4<Float>>.stride) else {
                    throw MetalEngineError.textureCreationFailed
                }
                enc.setBuffer(buffer, offset: 0, index: 0)
                enc.setBytes(&count, length: 4, index: 1)
                context.dispatch2D(encoder: enc, pipeline: context.localRetouch, width: width, height: height)
            }
            swap(&outRGBA,&inRGBA)
        }

        let finalImage = try context.makeCGImage(from: outRGBA)

        let diffImage = generateDiffHeatmap ? try difference(originalImage, finalImage, diffAmplification) : nil

        return GPUOutput(
            image: finalImage,
            diffHeatmap: diffImage,
            vaeMs: vaeMs,
            aiGrainMs: aiGrainMs,
            highFreqMs: highFreqMs
        )
    }

    func difference(_ original: CGImage, _ final: CGImage, _ gain: Float) throws -> CGImage {
        guard original.width == final.width, original.height == final.height else {
            throw MetalEngineError.imageConversionFailed
        }
        let before = try context.makeTexture(from: original)
        let after = try context.makeTexture(from: final)
        let diff = try context.makeTexture(width: final.width, height: final.height, pixelFormat: .rgba8Unorm)
        var u = DiffMapUniforms(amplification: gain)
        try runPass { encoder in
            encoder.setTexture(before, index: 0)
            encoder.setTexture(after, index: 1)
            encoder.setTexture(diff, index: 2)
            encoder.setBytes(&u, length: MemoryLayout<DiffMapUniforms>.stride, index: 0)
            context.dispatch2D(encoder: encoder, pipeline: context.diffMap, width: final.width, height: final.height)
        }
        return try context.makeCGImage(from: diff)
    }

    private func runPass(_ encode: (MTLComputeCommandEncoder) throws -> Void) throws {
        guard let cmd = context.commandQueue.makeCommandBuffer(),
              let encoder = cmd.makeComputeCommandEncoder() else {
            throw MetalEngineError.commandQueueFailed
        }
        try encode(encoder)
        encoder.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        if let error = cmd.error { throw error }
    }
}
