import ARKit
import Vision
import UIKit
import CoreImage
import Combine
import Speech
import AVFoundation

// MARK: - App Modes
enum AppMode {
    case detection // Tab 1: Just YOLO
    case description // Tab 2: Voice VLM
    case hybrid // Tab 3: Both
}

class HybridVisionManager: NSObject, ARSessionDelegate, ObservableObject, AVSpeechSynthesizerDelegate {
    
    // ARKit & CoreML Components
    var arSession: ARSession
    private var yoloRequest: VNCoreMLRequest?
    
    // UI State
    @Published var debugLog: String = "Select a mode below"
    @Published var currentMode: AppMode = .detection
    @Published var isListening: Bool = false
    @Published var spokenText: String = ""
    @Published var quotaStatus: String = ""
    
    let state = VueState()
    private let geminiAPI: GeminiAPI
    
    // VOICE COMPONENTS
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()
    
    // THROTTLING & FLAGS
    private var isGeminiProcessing = false
    private var isYoloProcessing = false
    private var lastGeminiCallTime: Date?
    private let minimumGeminiInterval: TimeInterval = 5.0
    
    // FIX: Frame processing throttling to prevent retention
    private var lastYoloProcessTime: Date?
    private let minimumYoloInterval: TimeInterval = 0.5 // Process max 2 frames/second
    
    // MARK: - Static method to load API key
    static func loadAPIKey() -> String {
        guard let path = Bundle.main.path(forResource: "Config", ofType: "plist"),
              let config = NSDictionary(contentsOfFile: path),
              let apiKey = config["GEMINI_API_KEY"] as? String else {
            fatalError("Config.plist not found or API key missing")
        }
        return apiKey
    }
    
    override init() {
        self.arSession = ARSession()
        self.geminiAPI = GeminiAPI(apiKey: Self.loadAPIKey())
        
        super.init()
        setupYOLO()
        setupAR()
        setupAudio()
        updateQuotaStatus()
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
    
    func setupAudio() {
        synthesizer.delegate = self
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            print("Audio Session Error: \(error)")
        }
    }
    
    func updateQuotaStatus() {
        quotaStatus = geminiAPI.getRateLimitStatus()
    }
    
    // MARK: - ARSession Loop
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // FIX: Throttle frame processing to prevent retention
        let now = Date()
        if let lastProcess = lastYoloProcessTime,
           now.timeIntervalSince(lastProcess) < minimumYoloInterval {
            return // Skip this frame
        }
        
        let pixelBuffer = frame.capturedImage
        
        switch currentMode {
        case .detection:
            lastYoloProcessTime = now
            runCoreML(pixelBuffer: pixelBuffer)
        case .description:
            break // Idle until voice command
        case .hybrid:
            lastYoloProcessTime = now
            runCoreML(pixelBuffer: pixelBuffer)
        }
    }
    
    // MARK: - System 1: YOLO
    func runCoreML(pixelBuffer: CVPixelBuffer) {
        guard !isYoloProcessing, let request = yoloRequest else { return }
        isYoloProcessing = true
        
        // FIX: Process on background queue and release immediately
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right)
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            do {
                try handler.perform([request])
            } catch {
                print("YOLO Error: \(error)")
            }
            // Ensure flag is reset even on error
            DispatchQueue.main.async {
                self?.isYoloProcessing = false
            }
        }
    }
    
    func handleYOLO(request: VNRequest) {
        guard let results = request.results as? [VNRecognizedObjectObservation] else {
            return
        }
        
        // FIX: Don't capture frame inside async Task - causes retention
        // Instead, process results immediately
        if currentMode == .detection, let top = results.first?.labels.first {
            DispatchQueue.main.async { [weak self] in
                self?.debugLog = "Detected: \(top.identifier) (\(Int(top.confidence * 100))%)"
            }
        }
        
        // For hybrid mode, we only track high-confidence detections
        // and don't need frame reference for every detection
        if currentMode == .hybrid {
            let highConfidenceResults = results.filter {
                ($0.labels.first?.confidence ?? 0) > 0.6
            }
            
            if let top = highConfidenceResults.first?.labels.first {
                DispatchQueue.main.async { [weak self] in
                    self?.debugLog = "Tracking: \(top.identifier)"
                }
            }
        }
    }
    
    func performRaycast(point: CGPoint, frame: ARFrame) -> SIMD3<Float>? {
        let query = frame.raycastQuery(from: point, allowing: .estimatedPlane, alignment: .any)
        let results = arSession.raycast(query)
        return results.first?.worldTransform.translation
    }
    
    // MARK: - VOICE INPUT
    func startListening() {
        if recognitionTask != nil {
            recognitionTask?.cancel()
            recognitionTask = nil
        }
        
        let audioSession = AVAudioSession.sharedInstance()
        try? audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
        try? audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        
        recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        let inputNode = audioEngine.inputNode
        guard let recognitionRequest = recognitionRequest else { return }
        
        recognitionRequest.shouldReportPartialResults = true
        
        recognitionTask = speechRecognizer?.recognitionTask(with: recognitionRequest) { [weak self] result, error in
            var isFinal = false
            if let result = result {
                DispatchQueue.main.async {
                    self?.spokenText = result.bestTranscription.formattedString
                }
                isFinal = result.isFinal
            }
            
            if error != nil || isFinal {
                self?.audioEngine.stop()
                inputNode.removeTap(onBus: 0)
                self?.recognitionRequest = nil
                self?.recognitionTask = nil
                DispatchQueue.main.async { self?.isListening = false }
            }
        }
        
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] (buffer, when) in
            self?.recognitionRequest?.append(buffer)
        }
        
        audioEngine.prepare()
        try? audioEngine.start()
        
        isListening = true
        debugLog = "🎤 Listening... Speak now."
    }
    
    func stopAndAnalyze() {
        if audioEngine.isRunning {
            audioEngine.stop()
            recognitionRequest?.endAudio()
            isListening = false
        }
        
        // Check if enough time has passed since last Gemini call
        if let lastCall = lastGeminiCallTime {
            let timeSinceLastCall = Date().timeIntervalSince(lastCall)
            if timeSinceLastCall < minimumGeminiInterval {
                let waitTime = Int(ceil(minimumGeminiInterval - timeSinceLastCall))
                debugLog = "⏳ Please wait \(waitTime) seconds before next analysis"
                speakResponse("Please wait \(waitTime) seconds")
                return
            }
        }
        
        // FIX: Capture frame once and release immediately
        guard let frame = arSession.currentFrame else {
            debugLog = "❌ No camera frame available"
            return
        }
        
        // Convert to UIImage immediately to release frame
        guard let uiImage = frame.capturedImage.toUIImage() else {
            debugLog = "❌ Failed to capture image"
            return
        }
        
        let promptToUse = spokenText.isEmpty ? "Describe this scene in 2 sentences for a blind person." : spokenText
        
        Task {
            await analyzeSceneWithGemini(image: uiImage, prompt: promptToUse)
        }
    }
    
    // MARK: - System 2: Gemini
    // FIX: Accept UIImage directly instead of ARFrame to prevent retention
    func analyzeSceneWithGemini(image: UIImage, prompt: String) async {
        guard !isGeminiProcessing else {
            await MainActor.run { self.debugLog = "⏳ Analysis already in progress..." }
            return
        }
        
        isGeminiProcessing = true
        lastGeminiCallTime = Date()
        
        synthesizer.stopSpeaking(at: .immediate)
        await MainActor.run {
            self.debugLog = "🔄 Analyzing scene..."
            self.updateQuotaStatus()
        }
        
        do {
            let responseText = try await geminiAPI.generateContent(prompt: prompt, image: image)
            await state.enrichObject(id: UUID(), description: responseText)
            await MainActor.run {
                self.debugLog = "✅ \(responseText)"
                self.updateQuotaStatus()
            }
            speakResponse(responseText)
        } catch let error as NSError {
            let errorMessage: String
            if error.code == 429 {
                errorMessage = error.localizedDescription
            } else {
                errorMessage = "Analysis failed. Please try again."
            }
            
            await MainActor.run {
                self.debugLog = "❌ \(errorMessage)"
                self.updateQuotaStatus()
            }
            speakResponse(errorMessage)
        }
        
        isGeminiProcessing = false
    }
    
    func speakResponse(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = 0.5
        
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        
        synthesizer.speak(utterance)
    }
    
    // Helper to satisfy ContentView call
    func triggerDescription() {
        stopAndAnalyze()
    }
}
