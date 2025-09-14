import SwiftUI

import simd

struct SolidPreset: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let color: Color
    let rgba: SIMD4<Float>
}

let solidPresets: [SolidPreset] = [
    SolidPreset(name: "Coral", color: Color(red: 1.00, green: 0.45, blue: 0.45), rgba: SIMD4(1.00, 0.45, 0.45, 1.0)),
    SolidPreset(name: "Aqua", color: Color(red: 0.20, green: 0.75, blue: 0.95), rgba: SIMD4(0.20, 0.75, 0.95, 1.0)),
    SolidPreset(name: "Mint", color: Color(red: 0.45, green: 0.90, blue: 0.65), rgba: SIMD4(0.45, 0.90, 0.65, 1.0)),
    SolidPreset(name: "Lavender", color: Color(red: 0.70, green: 0.60, blue: 0.95), rgba: SIMD4(0.70, 0.60, 0.95, 1.0)),
    SolidPreset(name: "Sun", color: Color(red: 1.00, green: 0.85, blue: 0.40), rgba: SIMD4(1.00, 0.85, 0.40, 1.0)),
    SolidPreset(name: "Cobalt", color: Color(red: 0.15, green: 0.35, blue: 0.95), rgba: SIMD4(0.15, 0.35, 0.95, 1.0)),
    SolidPreset(name: "Magenta", color: Color(red: 0.95, green: 0.25, blue: 0.75), rgba: SIMD4(0.95, 0.25, 0.75, 1.0)),
    SolidPreset(name: "Slate", color: Color(red: 0.25, green: 0.35, blue: 0.50), rgba: SIMD4(0.25, 0.35, 0.50, 1.0))
]
