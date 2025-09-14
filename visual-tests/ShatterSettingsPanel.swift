import SwiftUI

struct ShatterSettingsPanel: View {
    @Binding var params: ShatterParams
    @Binding var commitThreshold: CGFloat
    @Binding var verticalClamp: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Settings").font(.headline)
                Spacer()
                Button("Reset") { resetDefaults() }
                    .buttonStyle(.bordered)
            }

            Group {
                slider("Vacuum", binding(\.vacuumStrength), 200...3000, step: 10)
                slider("Drag", binding(\.dragCoeff), 0.50...0.99, step: 0.01)
                slider("Fade/s", binding(\.fadePerSecond), 0.0...3.0, step: 0.05)
                slider("Vertical Spread", binding(\.verticalSpread), 0...1200, step: 10)
            }

            Group {
                slider("Release Base", binding(\.releaseBase), 0.0...1.0, step: 0.02)
                slider("Release Bias", binding(\.releaseBiasScale), 0.0...1.0, step: 0.02)
                slider("Release Curve", binding(\.releaseCurve), 1.0...4.0, step: 0.05)
                slider("Release Jitter", binding(\.releaseJitter), 0.0...0.6, step: 0.02)
                slider("Release Impulse", binding(\.releaseImpulse), 0.0...0.3, step: 0.01)
            }

            Group {
                slider("Angle Jitter (rad)", binding(\.angularJitterRad), 0.0...0.5, step: 0.01)
                slider("Lateral Noise", binding(\.lateralNoiseAmp), 0.0...400.0, step: 5)
                slider("Noise Freq", binding(\.noiseFreq), 0.0...5.0, step: 0.1)
                Toggle("Deterministic Random", isOn: Binding<Bool>(
                    get: { params.deterministicRandom },
                    set: { params.deterministicRandom = $0 }
                ))
            }

            Group {
                Slider(value: Binding<Double>(
                    get: { Double(commitThreshold) },
                    set: { commitThreshold = CGFloat($0) }
                ), in: 20...160, step: 2) {
                    Text("Commit Threshold")
                } minimumValueLabel: { Text("20") } maximumValueLabel: { Text("160") }

                Slider(value: Binding<Double>(
                    get: { Double(verticalClamp) },
                    set: { verticalClamp = CGFloat($0) }
                ), in: 0...80, step: 2) {
                    Text("Vertical Clamp")
                } minimumValueLabel: { Text("0") } maximumValueLabel: { Text("80") }
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func resetDefaults() {
        params = ShatterParams()
        commitThreshold = 60
        verticalClamp = 30
    }

    private func binding(_ keyPath: WritableKeyPath<ShatterParams, Float>) -> Binding<Double> {
        Binding<Double>(
            get: { Double(params[keyPath: keyPath]) },
            set: { newValue in
                var copy = params
                copy[keyPath: keyPath] = Float(newValue)
                params = copy
            }
        )
    }

    @ViewBuilder private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }
}
