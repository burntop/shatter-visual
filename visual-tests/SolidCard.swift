import SwiftUI

struct SolidCard: View {
    let color: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(color)
        }
    }
}

#Preview {
    SolidCard(color: .blue)
        .frame(width: 320, height: 420)
        .padding()
        .background(Color(.systemBackground))
}