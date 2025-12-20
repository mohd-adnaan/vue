import SwiftUI
import ARKit

struct ContentView: View {
    @StateObject var visionManager = HybridVisionManager()
    @State private var selectedTab = 0
    
    var body: some View {
        ZStack {
            // Background AR View (Always active)
            ARViewContainer(session: visionManager.arSession)
                .edgesIgnoringSafeArea(.all)
            
            VStack {
                Spacer()
                
                // Debug Log Overlay
                Text(visionManager.debugLog)
                    .font(.body)
                    .bold()
                    .foregroundColor(.white)
                    .padding()
                    .background(Color.black.opacity(0.6))
                    .cornerRadius(12)
                    .padding(.horizontal)
                    .padding(.bottom, 10)
                
                // TAB BAR
                HStack {
                    // TAB 1: DETECTION
                    Button(action: {
                        selectedTab = 0
                        visionManager.currentMode = .detection
                        visionManager.debugLog = "Mode: Object Detection"
                    }) {
                        VStack {
                            Image(systemName: "viewfinder")
                            Text("Detect")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(selectedTab == 0 ? .yellow : .white)
                    
                    // TAB 2: VLM (Description)
                    Button(action: {
                        selectedTab = 1
                        visionManager.currentMode = .description
                        visionManager.debugLog = "Mode: VLM Description"
                    }) {
                        VStack {
                            Image(systemName: "text.bubble")
                            Text("Describe")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(selectedTab == 1 ? .yellow : .white)
                    
                    // TAB 3: HYBRID (Vue)
                    Button(action: {
                        selectedTab = 2
                        visionManager.currentMode = .hybrid
                        visionManager.debugLog = "Mode: Hybrid Vue"
                    }) {
                        VStack {
                            Image(systemName: "brain.head.profile")
                            Text("Vue")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(selectedTab == 2 ? .yellow : .white)
                }
                .padding()
                .background(Color.black.opacity(0.8))
                .cornerRadius(20)
                .padding()
            }
        }
        // Manual trigger button for Tab 2
        .overlay(alignment: .center) {
            if selectedTab == 1 {
                Button("Analyze Now") {
                    visionManager.triggerDescription()
                }
                .font(.title3)
                .padding()
                .background(.blue)
                .foregroundColor(.white)
                .cornerRadius(10)
                .padding(.bottom, 200) // Position above tabs
            }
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
