import SwiftUI
import MetalKit
import simd
import UIKit

struct ShatterMetalView: UIViewRepresentable {
    @Binding var isVisible: Bool
    let prefetch: Bool
    let useLocalOrigin: Bool
    let rotationRadians: CGFloat
    let cardOriginTL: CGPoint // New: SwiftUI top-left origin
    let cardSize: CGSize
    let configureTexture: () -> UIImage?
    let baseColorRGBA: SIMD4<Float>
    let params: ShatterParams
    let useTextureColor: Bool
    let onViewReady: (MTKView) -> Void
    let onConfiguredSize: (CGSize) -> Void

    init(
        isVisible: Binding<Bool>,
        prefetch: Bool,
        useLocalOrigin: Bool = true,
        rotationRadians: CGFloat = 0,
        cardOriginTL: CGPoint,
        cardSize: CGSize,
        configureTexture: @escaping () -> UIImage?,
        baseColorRGBA: SIMD4<Float>,
        params: ShatterParams = ShatterParams(),
        useTextureColor: Bool = false,
        onViewReady: @escaping (MTKView) -> Void,
        onConfiguredSize: @escaping (CGSize) -> Void
    ) {
        self._isVisible = isVisible
        self.prefetch = prefetch
        self.useLocalOrigin = useLocalOrigin
        self.rotationRadians = rotationRadians
        self.cardOriginTL = cardOriginTL
        self.cardSize = cardSize
        self.configureTexture = configureTexture
        self.baseColorRGBA = baseColorRGBA
        self.params = params
        self.useTextureColor = useTextureColor
        self.onViewReady = onViewReady
        self.onConfiguredSize = onConfiguredSize
    }

    final class Coord: ObservableObject {}

    class Coordinator {
        let view: MTKView
        let renderer: ShatterMetalRenderer
        var wasVisible: Bool = false
        init() {
            let v = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
            v.isOpaque = false
            v.backgroundColor = .clear
            v.framebufferOnly = false
            v.enableSetNeedsDisplay = false
            v.isPaused = false
            v.colorPixelFormat = .bgra8Unorm_srgb
            v.isUserInteractionEnabled = false
            renderer = ShatterMetalRenderer(view: v)
            view = v
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let v = context.coordinator.view
        onViewReady(v)
        return v
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        uiView.isHidden = !isVisible
        // Pause rendering when hidden to avoid pre-integrating physics before first drag
        uiView.isPaused = !isVisible
        // Match the snapshot's pixel scale to avoid size mismatches
        let scale = UIScreen.main.scale

        // Choose origin space: local to MTKView or global (full-screen)
        let originPx: CGPoint
        if useLocalOrigin {
            // MTKView sized to the card; card origin is (0,0)
            originPx = CGPoint(x: 0, y: 0)
        } else {
            // Global conversion in the MTKView's own bounds (match GeometryReader container)
            let originXPx = cardOriginTL.x * scale
            let originYPx = uiView.bounds.height * scale - (cardOriginTL.y + cardSize.height) * scale
            originPx = CGPoint(x: originXPx, y: originYPx)
        }

        let cardSizePx = CGSize(width: cardSize.width * scale, height: cardSize.height * scale)
        context.coordinator.renderer.setCardOrigin(originPx)
        context.coordinator.renderer.setRotation(Float(rotationRadians))
        context.coordinator.renderer.setParams(params)
        context.coordinator.renderer.setUseTextureColor(useTextureColor)
        // Configure when becoming visible if not already configured
        if isVisible && !context.coordinator.wasVisible {
            if !context.coordinator.renderer.isConfigured,
               let img = configureTexture(),
               let tex = uiView.device!.makeTexture(from: img) {
                context.coordinator.renderer.configure(texture: tex, cardOriginPx: originPx, cardSizePx: cardSizePx, cols: 320, rows: 190)
                onViewReady(uiView)
                let meshSize = CGSize(width: CGFloat(tex.width)/scale, height: CGFloat(tex.height)/scale)
                DispatchQueue.main.async { onConfiguredSize(meshSize) }
            }
        }

        // Pre-configure while hidden to avoid first-drag cost
        if !isVisible && prefetch {
            if !context.coordinator.renderer.isConfigured,
               let img = configureTexture(),
               let tex = uiView.device!.makeTexture(from: img) {
                context.coordinator.renderer.configure(texture: tex, cardOriginPx: originPx, cardSizePx: cardSizePx, cols: 320, rows: 190)
                let meshSize = CGSize(width: CGFloat(tex.width)/scale, height: CGFloat(tex.height)/scale)
                DispatchQueue.main.async { onConfiguredSize(meshSize) }
            }
        }
        // Keep renderer in sync even when already visible
        if isVisible && context.coordinator.wasVisible && context.coordinator.renderer.isConfigured {
            // Update origin continuously for smooth tracking
            context.coordinator.renderer.setCardOrigin(originPx)
        }

        // Update color every frame to ensure consistency
        context.coordinator.renderer.setColor(baseColorRGBA)
        // Reset when hidden so next show reconfigures texture
        if !isVisible && context.coordinator.wasVisible {
            context.coordinator.renderer.reset()
        }
        context.coordinator.wasVisible = isVisible
    }

    // Control API
    static func trickle(_ uiView: MTKView, direction: CGVector, progress: CGFloat) {
        let r = (uiView.delegate as! ShatterMetalRenderer)
        r.trickle(direction: direction, progress: progress)
    }
    static func commit(_ uiView: MTKView, direction: CGVector) {
        let r = (uiView.delegate as! ShatterMetalRenderer)
        r.commit(direction: direction)
    }
    static func cancel(_ uiView: MTKView) {
        let r = (uiView.delegate as! ShatterMetalRenderer)
        r.cancel()
    }
}
