import SwiftUI

struct ContentView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("Visual Explorations") {
                    NavigationLink("Shatter Color", destination: ShatterCardsMetalFullscreenView())
                    NavigationLink("Shatter Image", destination: ShatterImageMetalView())
                }
            }
            .navigationTitle("Index")
        }
    }
}

#Preview {
    ContentView()
}
