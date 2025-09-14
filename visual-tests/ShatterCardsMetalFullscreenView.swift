import SwiftUI
import MetalKit
import UIKit
import simd

struct ShatterCardsMetalFullscreenView: View {
    @State private var deck: [SolidPreset] = []
    @State private var drag: CGSize = .zero
    @State private var removingTop = false
    @State private var promoteProgress: CGFloat = 0
    @State private var previewAppear: CGFloat = 0

    // Metal overlay control
    @State private var showShatter = false
    @State private var mtkView: MTKView?
    @State private var topCardOpacity: Double = 1.0
    @State private var debugMeshSize: CGSize = .zero
    @State private var cachedSnapshot: UIImage? = nil
    @State private var shouldPrefetch: Bool = true

    private let cardSize = CGSize(width: 320, height: 420)
    @State private var params = ShatterParams()
    @State private var commitThreshold: CGFloat = 60
    @State private var verticalClamp: CGFloat = 30
    // Commit only on finger lift; track initial horizontal direction to allow reversal cancel
    @State private var initialSign: Int? = nil
    @State private var verticalMode: Bool = false
    @State private var showSettings: Bool = false

    var body: some View {
        GeometryReader { geo in
            let container = geo.size
            ZStack {
                Color.white.ignoresSafeArea()

                let visible = Array(deck.prefix(2))

                // Back/preview card
                if visible.count == 2 {
                    let preset = visible[1]
                    SolidCard(color: preset.color)
                        .frame(width: cardSize.width, height: cardSize.height)
                        .scaleEffect(0.95 + 0.05 * promoteProgress)
                        .opacity(0.6 + 0.4 * promoteProgress)
                        .offset(y: 18 * (1 - promoteProgress))
                        .scaleEffect(0.98 + 0.02 * (1 - previewAppear))
                        .opacity(0.85 + 0.15 * (1 - previewAppear))
                        .zIndex(0)
                }

                // Top card (visual; gestures captured by transparent overlay)
                if let top = visible.first {
                    SolidCard(color: top.color)
                        .frame(width: cardSize.width, height: cardSize.height)
                        .offset(x: drag.width, y: drag.height)
                        .rotationEffect(.degrees(Double(drag.width) * 0.06))
                        .zIndex(1)
                        .opacity(topCardOpacity)
                }

                // Fullscreen Metal shatter overlay
                let angleDeg: CGFloat = drag.width * 0.06
                let angleRad: CGFloat = angleDeg * .pi / 180.0
                let originTL = CGPoint(
                    x: (container.width - cardSize.width)/2 + drag.width,
                    y: (container.height - cardSize.height)/2 + drag.height
                )
                let baseColor: SIMD4<Float> = deck.first?.rgba ?? SIMD4<Float>(1,1,1,1)
                FullscreenShatterOverlay(
                    isVisible: $showShatter,
                    prefetch: shouldPrefetch,
                    container: container,
                    cardSize: cardSize,
                    originTL: originTL,
                    rotationRadians: -angleRad,
                    baseColor: baseColor,
                    params: params,
                    configureTexture: { [cachedSnapshot] in
                        if let img = cachedSnapshot { return img }
                        return snapshotTopCard()
                    },
                    onViewReady: { view in
                        DispatchQueue.main.async { mtkView = view }
                    },
                    onConfiguredSize: { meshSize in
                        debugMeshSize = meshSize
                        shouldPrefetch = false
                    }
                )
                .zIndex(2)
                
                // Transparent gesture layer always on top so drag works even with MTKView overlay
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(dragGesture(container: container))
                    .zIndex(3)

                if showSettings {
                    ScrollView {
                        ShatterSettingsPanel(params: $params, commitThreshold: $commitThreshold, verticalClamp: $verticalClamp)
                    }
                    .frame(maxWidth: 380)
                    .padding()
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(4)
                }
            }
            .onAppear {
                seedDeck()
                drag = .zero
                cachedSnapshot = snapshotTopCard()
                shouldPrefetch = true
            }
        }
        .navigationTitle("Shatter Color")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(showSettings ? "Hide Settings" : "Settings") { withAnimation { showSettings.toggle() } }
            }
        }
    }

    private func dragGesture(container: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 5)
            .onChanged { value in
                guard !removingTop else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                let dist = hypot(dx, dy)
                let progress = min(1, dist / 140)

                // Determine axis intent once movement is meaningful
                if initialSign == nil && !verticalMode && (abs(dx) > 8 || abs(dy) > 8) {
                    if abs(dy) > abs(dx) + 6 {
                        verticalMode = true
                    } else {
                        initialSign = (dx >= 0) ? 1 : -1
                    }
                }

                if verticalMode {
                    // Vertical elastic: no shatter overlay, limit vertical offset and snap back on end
                    let clampedY = max(-verticalClamp, min(verticalClamp, dy))
                    drag = CGSize(width: 0, height: clampedY)
                    if showShatter, let uiView = mtkView {
                        ShatterMetalView.cancel(uiView)
                        showShatter = false
                        withAnimation(.linear(duration: 0.08)) { topCardOpacity = 1 }
                    }
                    return
                }

                // Horizontal behavior (shatter)
                drag = value.translation
                if !showShatter {
                    showShatter = true
                    withAnimation(.linear(duration: 0.05)) { topCardOpacity = 0 }
                }
                if let uiView = mtkView {
                    let dir = CGVector(dx: dx, dy: -dy)
                    ShatterMetalView.trickle(uiView, direction: dir, progress: progress)

                    // Cancel if reversed across center relative to initial horizontal sign
                    if let s = initialSign, abs(dx) > 8 {
                        let currentSign = (dx >= 0) ? 1 : -1
                        if currentSign != s {
                            ShatterMetalView.cancel(uiView)
                            withAnimation(.linear(duration: 0.08)) { topCardOpacity = 1 }
                            showShatter = false
                            initialSign = nil
                        }
                    }
                }
            }
            .onEnded { value in
                guard !removingTop else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                let dir = CGVector(dx: dx, dy: -dy)
                if let uiView = mtkView {
                    if verticalMode {
                        // Snap back vertically; no shatter
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.90)) { drag = .zero }
                        verticalMode = false
                        initialSign = nil
                        return
                    }

                    let threshold: CGFloat = commitThreshold
                    let signMatches = (initialSign == nil) ? (abs(dx) > 0) : ((dx >= 0 ? 1 : -1) == initialSign)
                    if showShatter && signMatches && abs(dx) > threshold {
                        removingTop = true
                        ShatterMetalView.commit(uiView, direction: dir)
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) { promoteProgress = 1 }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                            advanceDeck()
                            cachedSnapshot = snapshotTopCard()
                            shouldPrefetch = true
                            previewAppear = 1
                            withAnimation(.easeOut(duration: 0.22)) { previewAppear = 0 }
                            drag = .zero
                            promoteProgress = 0
                            removingTop = false
                            showShatter = false
                            topCardOpacity = 1
                            initialSign = nil
                        }
                    } else {
                        ShatterMetalView.cancel(uiView)
                        withAnimation(.spring(response: 0.55, dampingFraction: 0.90)) { drag = .zero }
                        topCardOpacity = 1
                        showShatter = false
                        shouldPrefetch = true
                        initialSign = nil
                    }
                }
            }
    }

    private func seedDeck() {
        deck.removeAll()
        var last: SolidPreset? = nil
        for _ in 0..<4 {
            let next = randomPreset(excluding: last)
            deck.append(next)
            last = next
        }
    }

    private func advanceDeck() {
        if !deck.isEmpty { _ = deck.removeFirst() }
        let next = randomPreset(excluding: deck.last)
        deck.append(next)
    }

    private func randomPreset(excluding prev: SolidPreset?) -> SolidPreset {
        if solidPresets.isEmpty { return SolidPreset(name: "Default", color: .blue, rgba: SIMD4(0,0,1,1)) }
        var candidate = solidPresets.randomElement()!
        if let prev = prev, candidate == prev, solidPresets.count > 1 {
            let alt = solidPresets.filter { $0 != prev }
            if let pick = alt.randomElement() { candidate = pick }
        }
        return candidate
    }

    private func snapshotTopCard() -> UIImage? {
        guard let top = deck.first else { return nil }
        let card = SolidCard(color: top.color)
            .frame(width: cardSize.width, height: cardSize.height)
        let r = ImageRenderer(content: card)
        r.scale = UIScreen.main.scale
        return r.uiImage
    }
}

private struct FullscreenShatterOverlay: View {
    @Binding var isVisible: Bool
    let prefetch: Bool
    let container: CGSize
    let cardSize: CGSize
    let originTL: CGPoint
    let rotationRadians: CGFloat
    let baseColor: SIMD4<Float>
    let params: ShatterParams
    let configureTexture: () -> UIImage?
    let onViewReady: (MTKView) -> Void
    let onConfiguredSize: (CGSize) -> Void

    var body: some View {
        ShatterMetalView(
            isVisible: $isVisible,
            prefetch: prefetch,
            useLocalOrigin: false,
            rotationRadians: rotationRadians,
            cardOriginTL: originTL,
            cardSize: cardSize,
            configureTexture: configureTexture,
            baseColorRGBA: baseColor,
            params: params,
            onViewReady: onViewReady,
            onConfiguredSize: onConfiguredSize
        )
        .frame(width: container.width, height: container.height)
    }
}

#Preview { NavigationStack { ShatterCardsMetalFullscreenView() } }
