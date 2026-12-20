import SwiftUI

struct ContentView: View {
    @StateObject private var cameraManager = CameraManager()

    var body: some View {
        VStack(spacing: 20) {
            Text("Gesture Daemon")
                .font(.title)
                .fontWeight(.bold)
            
            Text(cameraManager.handStatus)
                .font(.monospaced(.body)())
                .padding()
                .background(Color.gray.opacity(0.2))
                .cornerRadius(8)
            
            Text("Wave your hand in front of your MacBook camera.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(width: 420, height: 220)
        .padding()
    }
}
