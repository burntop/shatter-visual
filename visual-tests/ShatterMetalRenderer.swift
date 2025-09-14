import Foundation
import Metal
import MetalKit
import SwiftUI
import simd

final class ShatterMetalRenderer: NSObject, MTKViewDelegate {
    struct Instance {
        var origin: SIMD2<Float>
        var size: SIMD2<Float>
        var uvRect: SIMD4<Float>
        var alpha: Float
    }

    struct Uniforms {
        var ortho: simd_float4x4
        var cardOrigin: SIMD2<Float>
        var cardSizePx: SIMD2<Float>
        var texSize: SIMD2<Float>
        var cols: UInt32
        var rows: UInt32
        var rotation: Float
    }
    struct ComputeUniforms {
        var tileSize: SIMD2<Float>
        var cols: UInt32
        var rows: UInt32
        var vacuumDir: SIMD2<Float>
        var dt: Float
        var time: Float
        var vacuumStrength: Float
        var verticalSpread: Float
        var dragCoeff: Float
        var fadePerSecond: Float
        var releaseProgress: Float
        var committed: UInt32
        var releaseBase: Float
        var releaseBiasScale: Float
        var releaseCurve: Float
        var releaseJitter: Float
        var releaseImpulse: Float
        var forceRelease: UInt32
        var angularJitterRad: Float
        var lateralNoiseAmp: Float
        var noiseFreq: Float
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var pipeline: MTLRenderPipelineState!
    private var vertexBuffer: MTLBuffer!
    private var instanceBuffer: MTLBuffer!
    private var dynamicBuffer: MTLBuffer!
    private var stateBuffer: MTLBuffer!
    private var computePSO: MTLComputePipelineState?
    private var uniforms = Uniforms(ortho: matrix_identity_float4x4, cardOrigin: .zero, cardSizePx: .zero, texSize: .zero, cols: 0, rows: 0, rotation: 0)
    private var cardOrigin: SIMD2<Float> = .zero
    private var texture: MTLTexture?
    var isConfigured: Bool { texture != nil }
    private var color: SIMD4<Float> = SIMD4(1,1,1,1)
    private var rotation: Float = 0
    private var useTextureColor: Bool = false

    // Particle state (CPU integrated)
    private var origins: [SIMD2<Float>] = []  // per-tile origin relative to card top-left
    private var velocities: [SIMD2<Float>] = []
    private var released: [Bool] = []
    private var alpha: [Float] = []
    private var uvRects: [SIMD4<Float>] = []
    private var baseOrigins: [SIMD2<Float>] = []
    private var sizePx: SIMD2<Float> = .zero
    private var cols: Int = 30
    private var rows: Int = 20
    private var vacuumDir: SIMD2<Float> = .zero
    private var isCommitted = false
    private var lastTime: TimeInterval = 0
    private var releaseProgress: Float = 0
    private var idleTime: Float = 0
    private var timeAccum: Float = 0

    // Tunables
    var vacuumStrength: Float = 1200   // px/s^2
    var dragCoeff: Float = 0.80        // per second damping
    var fadePerSecond: Float = 1.2
    var verticalSpread: Float = 600
    var releaseBase: Float = 0.20          // 20% can release at start
    var releaseBiasScale: Float = 0.60     // bias toward swipe side
    var releaseCurve: Float = 2.0          // ease-out curve exponent
    var releaseJitter: Float = 0.20        // random threshold jitter to avoid sheets
    var releaseImpulse: Float = 0.08       // fraction of vacuum applied as one-time impulse
    var deterministicRandom: Bool = true
    var autoReleaseDelay: Float = 1.0      // seconds without interaction before forcing release
    var angularJitterRad: Float = 0.08
    var lateralNoiseAmp: Float = 120
    var noiseFreq: Float = 2.0

    init(view: MTKView) {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue() else {
            fatalError("Metal not available")
        }
        device = dev
        queue = q
        super.init()

        view.device = dev
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.isOpaque = false
        view.delegate = self

        buildPipeline()
    }

    private func buildPipeline() {
        let library: MTLLibrary
        do { library = try device.makeDefaultLibrary(bundle: .main) } catch { fatalError("Metal library error: \(error)") }
        let vs = library.makeFunction(name: "vs_main")!
        let fs = library.makeFunction(name: "fs_main")!
        let cs = library.makeFunction(name: "integrate")
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vs
        desc.fragmentFunction = fs
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
        let att = desc.colorAttachments[0]!
        att.isBlendingEnabled = true
        att.rgbBlendOperation = .add
        att.alphaBlendOperation = .add
        att.sourceRGBBlendFactor = .sourceAlpha
        att.sourceAlphaBlendFactor = .sourceAlpha
        att.destinationRGBBlendFactor = .oneMinusSourceAlpha
        att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try! device.makeRenderPipelineState(descriptor: desc)
        if let cs { computePSO = try? device.makeComputePipelineState(function: cs) }

        // 6 vertices for a quad (we'll build in shader; no per-vertex buffer necessary)
        vertexBuffer = device.makeBuffer(length: 1, options: [])
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        uniforms.ortho = orthoMatrix(width: Float(size.width), height: Float(size.height))
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let rpd = view.currentRenderPassDescriptor else { return }

        // integrate on GPU if available; otherwise fall back to CPU
        if let computePSO, let stateBuffer, let dynamicBuffer {
            let now = CACurrentMediaTime()
            let dt: Float = (lastTime == 0) ? 1/60 : Float(now - lastTime)
            lastTime = now
            // update idle time for auto-release
            if !isCommitted { idleTime += dt } else { idleTime = 0 }
            let force: UInt32 = (!isCommitted && idleTime >= autoReleaseDelay) ? 1 : 0
            timeAccum += dt

            var cu = ComputeUniforms(
                tileSize: sizePx,
                cols: UInt32(cols),
                rows: UInt32(rows),
                vacuumDir: vacuumDir,
                dt: dt,
                time: timeAccum,
                vacuumStrength: vacuumStrength,
                verticalSpread: verticalSpread,
                dragCoeff: dragCoeff,
                fadePerSecond: fadePerSecond,
                releaseProgress: releaseProgress,
                committed: isCommitted ? 1 : 0,
                releaseBase: releaseBase,
                releaseBiasScale: releaseBiasScale,
                releaseCurve: releaseCurve,
                releaseJitter: releaseJitter,
                releaseImpulse: releaseImpulse,
                forceRelease: force,
                angularJitterRad: angularJitterRad,
                lateralNoiseAmp: lateralNoiseAmp,
                noiseFreq: noiseFreq
            )

            let cmd = queue.makeCommandBuffer()!
            if let encC = cmd.makeComputeCommandEncoder() {
                encC.setComputePipelineState(computePSO)
                encC.setBuffer(stateBuffer, offset: 0, index: 0)
                encC.setBuffer(dynamicBuffer, offset: 0, index: 1)
                encC.setBytes(&cu, length: MemoryLayout<ComputeUniforms>.stride, index: 2)
                let total = cols * rows
                let w = computePSO.threadExecutionWidth
                let tg = MTLSize(width: w, height: 1, depth: 1)
                // Use uniform threadgroups for simulator/device compatibility
                let groups = MTLSize(width: (total + w - 1) / w, height: 1, depth: 1)
                encC.dispatchThreadgroups(groups, threadsPerThreadgroup: tg)
                encC.endEncoding()

                if let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
                    enc.setRenderPipelineState(pipeline)
                    uniforms.cardOrigin = cardOrigin
                    uniforms.cols = UInt32(cols)
                    uniforms.rows = UInt32(rows)
                    uniforms.rotation = rotation
                    enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
                    enc.setVertexBuffer(dynamicBuffer, offset: 0, index: 1)
                    if let tex = texture { enc.setFragmentTexture(tex, index: 0) }
                    var c = color
                    enc.setFragmentBytes(&c, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
                    var useTex: UInt32 = useTextureColor ? 1 : 0
                    enc.setFragmentBytes(&useTex, length: MemoryLayout<UInt32>.stride, index: 2)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: cols*rows)
                    enc.endEncoding()
                }
                cmd.present(drawable)
                cmd.commit()
                return
            }
        }

        // Fallback rendering if compute path not available: draw intact card using current dynamic buffer
        guard let db = dynamicBuffer else { return }
        let cmd = queue.makeCommandBuffer()!
        if let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
            enc.setRenderPipelineState(pipeline)
            uniforms.cardOrigin = cardOrigin
            uniforms.cols = UInt32(cols)
            uniforms.rows = UInt32(rows)
            uniforms.rotation = rotation
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.setVertexBuffer(db, offset: 0, index: 1)
            if let tex = texture { enc.setFragmentTexture(tex, index: 0) }
            var c = color
            enc.setFragmentBytes(&c, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            var useTex: UInt32 = useTextureColor ? 1 : 0
            enc.setFragmentBytes(&useTex, length: MemoryLayout<UInt32>.stride, index: 2)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: cols*rows)
            enc.endEncoding()
        }
        cmd.present(drawable)
        cmd.commit()
    }

    func configure(texture: MTLTexture, cardOriginPx: CGPoint, cardSizePx: CGSize, cols: Int = 30, rows: Int = 20) {
        self.texture = texture
        self.cols = cols
        self.rows = rows
        self.cardOrigin = SIMD2(Float(cardOriginPx.x), Float(cardOriginPx.y))
        sizePx = SIMD2(Float(cardSizePx.width) / Float(cols), Float(cardSizePx.height) / Float(rows))

        let uStep = 1.0 / Float(texture.width)
        let vStep = 1.0 / Float(texture.height)

        origins.removeAll(keepingCapacity: true)
        baseOrigins.removeAll(keepingCapacity: true)
        velocities.removeAll(keepingCapacity: true)
        released.removeAll(keepingCapacity: true)
        alpha.removeAll(keepingCapacity: true)
        uvRects.removeAll(keepingCapacity: true)
        // vSign removed in GPU path

        for r in 0..<rows {
            for c in 0..<cols {
                let ox = Float(c) * sizePx.x
                let oy = Float(rows - 1 - r) * sizePx.y // flip so top row maps correctly
                let base = SIMD2(ox, oy)
                baseOrigins.append(base)
                origins.append(base)
                velocities.append(.zero)
                released.append(false)
                alpha.append(1.0)

                // UV rect for this tile in texture space (flip V so top row maps correctly)
                let u0 = Float(c) * Float(texture.width) / Float(cols) * uStep
                let u1 = Float(c + 1) * Float(texture.width) / Float(cols) * uStep
                let vTop = 1.0 - Float(r) * Float(texture.height) / Float(rows) * vStep
                let vBottom = 1.0 - Float(r + 1) * Float(texture.height) / Float(rows) * vStep
                let v0 = vBottom
                let v1 = vTop
                uvRects.append(SIMD4(u0, v0, u1, v1))
            }
        }

        // Vertex shader derives tile rects and UVs; no per-tile instance buffer needed
        instanceBuffer = nil
        uniforms.cardOrigin = self.cardOrigin
        // Snap tiling to snapshot's exact pixel size
        uniforms.cardSizePx = SIMD2(Float(texture.width), Float(texture.height))
        uniforms.texSize = SIMD2(Float(texture.width), Float(texture.height))
        uniforms.cols = UInt32(cols)
        uniforms.rows = UInt32(rows)
        // allocate GPU state + dynamic buffers
        struct State { var disp: SIMD2<Float>; var vel: SIMD2<Float>; var alpha: Float; var vSign: Float; var released: UInt32; var rand: Float }
        let count = rows * cols
        stateBuffer = device.makeBuffer(length: count * MemoryLayout<State>.stride, options: .storageModeShared)
        // dynamic buffer uses 16-byte stride to match metal Dyn layout
        dynamicBuffer = device.makeBuffer(length: count * 16, options: .storageModeShared)
        if let ptr = stateBuffer?.contents().bindMemory(to: State.self, capacity: count) {
            for i in 0..<count {
                let r: Float
                let s: Float
                if deterministicRandom {
                    // Stable per-tile random based on index
                    let x = sin(Float(i) * 12.9898) * 43758.5453
                    r = x - floor(x)
                    s = (r > 0.5) ? 1.0 : -1.0
                } else {
                    r = Float.random(in: 0...1)
                    s = Bool.random() ? 1.0 : -1.0
                }
                ptr[i] = State(disp: .zero, vel: .zero, alpha: 1.0, vSign: s, released: 0, rand: r)
            }
        }
        // Initialize dynamic buffer (disp=0, alpha=1) with correct 16-byte stride
        if let dptr = dynamicBuffer?.contents() {
            for i in 0..<count {
                let base = dptr.advanced(by: i * 16)
                base.bindMemory(to: SIMD2<Float>.self, capacity: 1).pointee = .zero
                base.advanced(by: MemoryLayout<SIMD2<Float>>.stride)
                    .bindMemory(to: Float.self, capacity: 1).pointee = 1.0
                // pad float left as don't care
            }
        }
        isCommitted = false
        lastTime = 0
    }

    func setCardOrigin(_ origin: CGPoint) { cardOrigin = SIMD2(Float(origin.x), Float(origin.y)) }
    func setRotation(_ radians: Float) { rotation = radians }

    func trickle(direction: CGVector, progress: CGFloat) {
        guard !isCommitted else { return }
        vacuumDir = simd_normalize(SIMD2(Float(direction.dx), Float(direction.dy)))
        releaseProgress = min(1, max(0, Float(progress)))
        idleTime = 0
    }

    func commit(direction: CGVector) {
        isCommitted = true
        vacuumDir = simd_normalize(SIMD2(Float(direction.dx), Float(direction.dy)))
        releaseProgress = 1
        idleTime = 0
    }

    func cancel() {
        guard !isCommitted else { return }
        if let sb = stateBuffer {
            struct State { var disp: SIMD2<Float>; var vel: SIMD2<Float>; var alpha: Float; var vSign: Float; var released: UInt32 }
            let count = rows * cols
            let ptr = sb.contents().bindMemory(to: State.self, capacity: count)
            for i in 0..<count { ptr[i].disp = .zero; ptr[i].vel = .zero; ptr[i].alpha = 1.0; ptr[i].released = 0 }
        }
        releaseProgress = 0
        idleTime = 0
    }

    func reset() {
        texture = nil
        origins.removeAll()
        velocities.removeAll()
        released.removeAll()
        alpha.removeAll()
        uvRects.removeAll()
        isCommitted = false
        lastTime = 0
        releaseProgress = 0
        vacuumDir = .zero
        idleTime = 0
        timeAccum = 0
    }

    func setParams(_ p: ShatterParams) {
        vacuumStrength = p.vacuumStrength
        dragCoeff = p.dragCoeff
        fadePerSecond = p.fadePerSecond
        verticalSpread = p.verticalSpread
        releaseBase = p.releaseBase
        releaseBiasScale = p.releaseBiasScale
        releaseCurve = p.releaseCurve
        releaseJitter = p.releaseJitter
        releaseImpulse = p.releaseImpulse
        deterministicRandom = p.deterministicRandom
        angularJitterRad = p.angularJitterRad
        lateralNoiseAmp = p.lateralNoiseAmp
        noiseFreq = p.noiseFreq
    }

    // CPU fallback integrator removed; GPU compute path handles physics.

    func setColor(_ rgba: SIMD4<Float>) {
        color = rgba
    }
    func setUseTextureColor(_ on: Bool) { useTextureColor = on }

    private func orthoMatrix(width: Float, height: Float) -> simd_float4x4 {
        // maps pixel coords (0..w, 0..h) with origin bottom-left to clip
        let sx: Float = 2.0 / width
        let sy: Float = 2.0 / height
        return simd_float4x4(
            SIMD4(sx,   0, 0, 0),
            SIMD4(0,  sy, 0, 0),
            SIMD4(0,   0, 1, 0),
            SIMD4(-1, -1, 0, 1)
        )
    }
}

extension MTLDevice {
    func makeTexture(from image: UIImage) -> MTLTexture? {
        guard let cg = image.cgImage else { return nil }
        let width = cg.width
        let height = cg.height
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderRead]
        guard let tex = makeTexture(descriptor: desc) else { return nil }

        var data = [UInt8](repeating: 0, count: width * height * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: width * 4)
        return tex
    }
}
