import Foundation

struct ShatterParams: Equatable {
    var vacuumStrength: Float = 1200    // px/s^2
    var dragCoeff: Float = 0.80         // per second damping
    var fadePerSecond: Float = 1.2
    var verticalSpread: Float = 600

    var releaseBase: Float = 0.20       // 0..1 fraction released at start
    var releaseBiasScale: Float = 0.60  // 0..1 added weight toward swipe side
    var releaseCurve: Float = 2.0       // >=1, ease-out exponent
    var releaseJitter: Float = 0.20     // 0..1 threshold jitter to avoid sheets
    var releaseImpulse: Float = 0.08    // 0..0.3 initial impulse scale

    var deterministicRandom: Bool = true

    // Flow variation to avoid "sheets"
    var angularJitterRad: Float = 0.08  // radians of per-tile angle jitter around vacuumDir
    var lateralNoiseAmp: Float = 120.0  // px/s^2 lateral noise acceleration amplitude
    var noiseFreq: Float = 2.0          // Hz for lateral noise modulation
}
