import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack {
            Image(systemName: "water.waves")
                .imageScale(.large)
                .foregroundStyle(.tint)
            Text("Hello, world!")
        }
        .padding()
    }
}

#Preview {
    ContentView()
}
