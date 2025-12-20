import SwiftUI
import ARKit

struct ContentView: View {
    @StateObject var visionManager = HybridVisionManager()
    @State private var selectedTab = 0
    
    var body: some View {
        ZStack {
            ARViewContainer(session: visionManager.arSession)
                .edgesIgnoringSafeArea(.all)
            
            VStack {
                Spacer()
                
                // Live Transcript
                VStack(spacing: 8) {
                    if visionManager.isListening {
                        Text(visionManager.spokenText.isEmpty ? "Say something..." : visionManager.spokenText)
                            .font(.title3)
                            .fontWeight(.semibold)
                            .foregroundColor(.yellow)
                            .padding()
                            .background(Color.black.opacity(0.7))
                            .cornerRadius(12)
                    }
                    
                    Text(visionManager.debugLog)
                        .font(.body)
                        .foregroundColor(.white)
                        .padding(8)
                        .background(Color.black.opacity(0.6))
                        .cornerRadius(8)
                }
                .padding(.horizontal)
                .padding(.bottom, 20)
                
                // Voice Control Button
                if selectedTab == 1 || selectedTab == 2 {
                    Button(action: {
                        if visionManager.isListening {
                            visionManager.stopAndAnalyze()
                        } else {
                            visionManager.spokenText = ""
                            visionManager.startListening()
                        }
                    }) {
                        HStack {
                            Image(systemName: visionManager.isListening ? "waveform.circle.fill" : "mic.circle.fill")
                                .font(.system(size: 40))
                            Text(visionManager.isListening ? "Tap to Analyze" : "Voice Command")
                                .fontWeight(.bold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(visionManager.isListening ? Color.red : Color.blue)
                        .foregroundColor(.white)
                        .cornerRadius(15)
                    }
                    .padding(.horizontal, 40)
                    .padding(.bottom, 10)
                }
                
                // Tab Bar
                HStack {
                    tabButton(icon: "viewfinder", text: "Detect", index: 0, mode: .detection)
                    tabButton(icon: "text.bubble", text: "Describe", index: 1, mode: .description)
                    tabButton(icon: "brain.head.profile", text: "Vue", index: 2, mode: .hybrid)
                }
                .padding()
                .background(Color.black.opacity(0.85))
                .cornerRadius(20)
                .padding(.horizontal)
                .padding(.bottom)
            }
        }
    }
    
    func tabButton(icon: String, text: String, index: Int, mode: AppMode) -> some View {
        Button(action: {
            selectedTab = index
            visionManager.currentMode = mode
            visionManager.isListening = false
            visionManager.debugLog = "Mode: \(text)"
        }) {
            VStack {
                Image(systemName: icon).font(.system(size: 20))
                Text(text).font(.caption)
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(selectedTab == index ? .yellow : .gray)
        }
    }
}

struct ARViewContainer: UIViewRepresentable {
    var session: ARSession
    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = session
        view.autoenablesDefaultLighting = true
        return view
    }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}
