import ARKit
import Vision
import UIKit
import CoreImage
import Combine

// MARK: - App Modes
enum AppMode {
    case detection // Tab 1: Just YOLO
    case description // Tab 2: Just Gemini
    case hybrid // Tab 3: Both
}

class HybridVisionManager: NSObject, ARSessionDelegate, ObservableObject {
    
    // ARKit & CoreML Components
    var arSession: ARSession
    private var yoloRequest: VNCoreMLRequest?
    
    // UI State
    @Published var debugLog: String = "Initializing..."
    @Published var currentMode: AppMode = .detection
    
    let state = VueState()
    private let geminiAPI: GeminiAPI
    
    // THROTTLING & FLAGS
    private var isGeminiProcessing = false
    private var isYoloProcessing = false
    
    // Safety: Only allow 1 request every 5 seconds to prevent 429 loops
    private var lastGeminiRequestTime: Date = Date.distantPast
    private let minimumInterval: TimeInterval = 5.0
    
    override init() {
        self.arSession = ARSession()
        // Replace with your actual key
        self.geminiAPI = GeminiAPI(apiKey: "AIzaSyAerT60O3fb52ZSyWupQQ7351YwOcV8SEU")
        
        super.init()
        setupYOLO()
        setupAR()
    }
    
    func setupAR() {
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        arSession.delegate = self
        arSession.run(config)
    }
    
    func setupYOLO() {
        do {
            let config = MLModelConfiguration()
            let yoloModel = try YOLOv3Tiny(configuration: config)
            let visionModel = try VNCoreMLModel(for: yoloModel.model)
            
            self.yoloRequest = VNCoreMLRequest(model: visionModel) { [weak self] request, error in
                self?.handleYOLO(request: request)
            }
            self.yoloRequest?.imageCropAndScaleOption = .scaleFill
        } catch {
            self.debugLog = "Model Error: \(error.localizedDescription)"
        }
    }
    
    // MARK: - The Loop (60 Hz)
    
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let pixelBuffer = frame.capturedImage
        
        switch currentMode {
        case .detection:
            // Tab 1: Fast updates, no Gemini
            runCoreML(pixelBuffer: pixelBuffer)
            
        case .description:
            // Tab 2: Manual trigger only (handled by button)
            break
            
        case .hybrid:
            // Tab 3: Run both
            runCoreML(pixelBuffer: pixelBuffer)
            if shouldRunGemini() {
                Task { await analyzeSceneWithGemini(frame: frame) }
            }
        }
    }
    
    // MARK: - System 1: YOLO
    
    func runCoreML(pixelBuffer: CVPixelBuffer) {
        // Drop frame if YOLO is backing up
        guard !isYoloProcessing, let request = yoloRequest else { return }
        isYoloProcessing = true
        
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right)
        DispatchQueue.global(qos: .userInteractive).async {
            try? handler.perform([request])
        }
    }
    
    func handleYOLO(request: VNRequest) {
        defer { isYoloProcessing = false }
        
        guard let results = request.results as? [VNRecognizedObjectObservation] else { return }
        
        Task {
            guard let currentFrame = arSession.currentFrame else { return }
            
            // UI Feedback for Detection Mode
            if currentMode == .detection, let top = results.first?.labels.first {
                await MainActor.run {
                    self.debugLog = "Detected: \(top.identifier) (\(Int(top.confidence * 100))%)"
                }
            }
            
            for observation in results {
                let label = observation.labels.first?.identifier ?? "unknown"
                let confidence = observation.labels.first?.confidence ?? 0
                
                if confidence > 0.4 {
                    let boxCenter = CGPoint(x: observation.boundingBox.midX, y: 1 - observation.boundingBox.midY)
                    if let position = performRaycast(point: boxCenter, frame: currentFrame) {
                        let id = UUID()
                        await state.updateObject(id: id, label: label, confidence: confidence, position: position)
                    }
                }
            }
        }
    }
    
    func performRaycast(point: CGPoint, frame: ARFrame) -> SIMD3<Float>? {
        let query = frame.raycastQuery(from: point, allowing: .estimatedPlane, alignment: .any)
        let results = arSession.raycast(query)
        return results.first?.worldTransform.translation
    }
    
    // MARK: - System 2: Gemini
    
    // Fixes "Value has no member triggerDescription" in ContentView
    func triggerDescription() {
        guard let frame = arSession.currentFrame else { return }
        Task {
            await analyzeSceneWithGemini(frame: frame)
        }
    }
    
    func analyzeSceneWithGemini(frame: ARFrame) async {
        guard !isGeminiProcessing else { return }
        
        // Safety Check: Enforce 5 second cooldown to prevent Quota issues
        let timeSince = Date().timeIntervalSince(lastGeminiRequestTime)
        if timeSince < minimumInterval {
            print("⏳ Throttled. Waiting...")
            return
        }
        
        isGeminiProcessing = true
        lastGeminiRequestTime = Date() // Update timer immediately
        
        guard let uiImage = frame.capturedImage.toUIImage() else {
            isGeminiProcessing = false
            return
        }
        
        await MainActor.run { self.debugLog = "Gemini: Thinking..." }
        
        let prompt = "Describe the path ahead. Is it safe to cross? Be brief."
        
        do {
            let text = try await geminiAPI.generateContent(prompt: prompt, image: uiImage)
            print("Gemini Response: \(text)")
            
            await state.enrichObject(id: UUID(), description: text)
            await MainActor.run { self.debugLog = "Gemini: \(text)" }
            
        } catch {
            print("Gemini Fail: \(error)")
            await MainActor.run { self.debugLog = "Error. Retrying later." }
        }
        
        isGeminiProcessing = false
    }
    
    private func shouldRunGemini() -> Bool {
        let timeSince = Date().timeIntervalSince(lastGeminiRequestTime)
        return !isGeminiProcessing && timeSince > minimumInterval
    }
}
