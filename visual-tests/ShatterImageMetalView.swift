import SwiftUI
import PhotosUI
import MetalKit

struct ShatterImageMetalView: View {
    @State private var selectedItem: PhotosPickerItem? = nil
    @State private var selectedImage: UIImage? = nil

    @State private var drag: CGSize = .zero
    @State private var removingTop = false
    @State private var showShatter = false
    @State private var mtkView: MTKView?
    @State private var topImageOpacity: Double = 1.0
    @State private var debugMeshSize: CGSize = .zero
    @State private var params = ShatterParams(
        vacuumStrength: 1400,
        dragCoeff: 0.86,
        fadePerSecond: 1.2,
        verticalSpread: 520,
        releaseBase: 0.18,
        releaseBiasScale: 0.60,
        releaseCurve: 2.0,
        releaseJitter: 0.30,
        releaseImpulse: 0.06,
        deterministicRandom: true,
        angularJitterRad: 0.12,
        lateralNoiseAmp: 220,
        noiseFreq: 2.5
    )
    @State private var commitThreshold: CGFloat = 60
    @State private var verticalClamp: CGFloat = 30
    @State private var initialSign: Int? = nil
    @State private var imageSize: CGSize = CGSize(width: 300, height: 300)
    @State private var overlayKey: Int = 0
    @State private var showSettings = false

    var body: some View {
        GeometryReader { geo in
            let container = geo.size
            ZStack {
                Color.white.ignoresSafeArea()

                // Top intact image (hidden when shattering)
                let angleDeg: CGFloat = drag.width * 0.06
                let angleRad: CGFloat = angleDeg * .pi / 180.0
                if let ui = selectedImage {
                    Image(uiImage: ui)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: imageSize.width, height: imageSize.height)
                        .offset(x: drag.width, y: drag.height)
                        .rotationEffect(.degrees(Double(angleDeg)))
                        .zIndex(1)
                        .opacity(topImageOpacity)
                } else {
                    placeholderView
                        .frame(width: imageSize.width, height: imageSize.height)
                        .offset(x: drag.width, y: drag.height)
                        .rotationEffect(.degrees(Double(angleDeg)))
                        .zIndex(1)
                        .opacity(topImageOpacity)
                }

                // Fullscreen Metal shatter overlay (uses texture color)
                let originTL = CGPoint(
                    x: (container.width - imageSize.width)/2 + drag.width,
                    y: (container.height - imageSize.height)/2 + drag.height
                )
                ShatterMetalView(
                    isVisible: $showShatter,
                    prefetch: true,
                    useLocalOrigin: false,
                    rotationRadians: -angleRad,
                    cardOriginTL: originTL,
                    cardSize: imageSize,
                    configureTexture: { snapshotDisplayedImage() },
                    baseColorRGBA: SIMD4<Float>(1,1,1,1),
                    params: params,
                    useTextureColor: true,
                    onViewReady: { view in DispatchQueue.main.async { mtkView = view } },
                    onConfiguredSize: { size in debugMeshSize = size }
                )
                .frame(width: container.width, height: container.height)
                .zIndex(2)
                .id(overlayKey)

                VStack {
                    PhotosPicker(selection: $selectedItem, matching: .images, photoLibrary: .shared()) {
                        Label("Pick Photo", systemImage: "photo.on.rectangle")
                    }
                    .buttonStyle(.bordered)
                    .padding(.top, 8)
                    Spacer()
                }
                .zIndex(4)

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
                    .zIndex(5)
                }

            }
        }
        .onChange(of: selectedItem) { _, newItem in
            guard let item = newItem else { return }
            Task { await loadImage(item: item) }
        }
        .onChange(of: selectedImage) { _, img in
            if let img, img.size.width > 0, img.size.height > 0 {
                DispatchQueue.main.async {
                    imageSize = fitSize(imageSize: img.size, max: CGSize(width: 320, height: 420))
                    topImageOpacity = 1
                    showShatter = false
                    drag = .zero
                    initialSign = nil
                    overlayKey &+= 1
                }
            }
        }
        .navigationTitle("Shatter Image")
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

                if initialSign == nil && (abs(dx) > 8 || abs(dy) > 8) {
                    if abs(dy) > abs(dx) + 6 {
                        // vertical elastic only
                        initialSign = 0
                    } else {
                        initialSign = (dx >= 0) ? 1 : -1
                    }
                }

                if initialSign == 0 {
                    // vertical elastic
                    let clampedY = max(-verticalClamp, min(verticalClamp, dy))
                    drag = CGSize(width: 0, height: clampedY)
                    if showShatter, let ui = mtkView { ShatterMetalView.cancel(ui); showShatter = false; topImageOpacity = 1 }
                    return
                }

                drag = value.translation
                if !showShatter { showShatter = true; withAnimation(.linear(duration: 0.05)) { topImageOpacity = 0 } }
                if let uiView = mtkView {
                    let dir = CGVector(dx: dx, dy: -dy)
                    ShatterMetalView.trickle(uiView, direction: dir, progress: progress)
                    if let s = initialSign, s != 0, abs(dx) > 8 {
                        let currentSign = (dx >= 0) ? 1 : -1
                        if currentSign != s {
                            ShatterMetalView.cancel(uiView)
                            withAnimation(.linear(duration: 0.08)) { topImageOpacity = 1 }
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
                    if initialSign == 0 {
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.90)) { drag = .zero }
                        initialSign = nil
                        return
                    }
                    let signMatches = (initialSign == nil) ? (abs(dx) > 0) : ((dx >= 0 ? 1 : -1) == initialSign)
                    if showShatter && signMatches && abs(dx) > commitThreshold {
                        removingTop = true
                        ShatterMetalView.commit(uiView, direction: dir)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                            // Reset state post-commit
                            drag = .zero
                            removingTop = false
                            showShatter = false
                            topImageOpacity = 1
                            initialSign = nil
                        }
                    } else {
                        ShatterMetalView.cancel(uiView)
                        withAnimation(.spring(response: 0.55, dampingFraction: 0.90)) { drag = .zero }
                        topImageOpacity = 1
                        showShatter = false
                        initialSign = nil
                    }
                }
            }
    }

    private func snapshotDisplayedImage() -> UIImage? {
        let content: AnyView
        if let ui = selectedImage {
            content = AnyView(
                Image(uiImage: ui)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: imageSize.width, height: imageSize.height)
            )
        } else {
            content = AnyView(
                placeholderView
                    .frame(width: imageSize.width, height: imageSize.height)
            )
        }
        let r = ImageRenderer(content: content)
        r.scale = UIScreen.main.scale
        return r.uiImage
    }

    @ViewBuilder private var placeholderView: some View {
        ZStack {
            LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "photo")
                .resizable()
                .scaledToFit()
                .foregroundStyle(.white)
                .padding(40)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func placeholderUIImage() -> UIImage? {
        let v = placeholderView
            .frame(width: imageSize.width, height: imageSize.height)
        let r = ImageRenderer(content: v)
        r.scale = UIScreen.main.scale
        return r.uiImage
    }

    private func fitSize(imageSize: CGSize, max: CGSize) -> CGSize {
        let wr = max.width / imageSize.width
        let hr = max.height / imageSize.height
        let s = min(wr, hr)
        return CGSize(width: imageSize.width * s, height: imageSize.height * s)
    }

    private func loadImage(item: PhotosPickerItem) async {
        // Load Data -> UIImage (UIImage does not conform to Transferable on some runtimes)
        if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) {
            await MainActor.run { selectedImage = img }
            return
        }
    }
}
