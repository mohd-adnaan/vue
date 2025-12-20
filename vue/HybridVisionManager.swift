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
    
    override init() {
        self.arSession = ARSession()
        // Replace with your actual key
        self.geminiAPI = GeminiAPI(apiKey: "AIzaSyCLINhuxUKyCH2A2g8BU5urvqAb-zD7BjQ")
        
        super.init()
        setupYOLO()
        setupAR()
        setupAudio()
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
    
    // MARK: - ARSession Loop
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let pixelBuffer = frame.capturedImage
        
        switch currentMode {
        case .detection:
            runCoreML(pixelBuffer: pixelBuffer)
        case .description:
            break // Idle until voice command
        case .hybrid:
            runCoreML(pixelBuffer: pixelBuffer)
        }
    }
    
    // MARK: - System 1: YOLO
    func runCoreML(pixelBuffer: CVPixelBuffer) {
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
        
        recognitionTask = speechRecognizer?.recognitionTask(with: recognitionRequest) { result, error in
            var isFinal = false
            if let result = result {
                DispatchQueue.main.async {
                    self.spokenText = result.bestTranscription.formattedString
                }
                isFinal = result.isFinal
            }
            
            if error != nil || isFinal {
                self.audioEngine.stop()
                inputNode.removeTap(onBus: 0)
                self.recognitionRequest = nil
                self.recognitionTask = nil
                DispatchQueue.main.async { self.isListening = false }
            }
        }
        
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { (buffer, when) in
            self.recognitionRequest?.append(buffer)
        }
        
        audioEngine.prepare()
        try? audioEngine.start()
        
        isListening = true
        debugLog = "Listening... Speak now."
    }
    
    func stopAndAnalyze() {
        if audioEngine.isRunning {
            audioEngine.stop()
            recognitionRequest?.endAudio()
            isListening = false
        }
        
        guard let frame = arSession.currentFrame else { return }
        let promptToUse = spokenText.isEmpty ? "Describe the scene ahead for a blind user." : spokenText
        
        Task {
            await analyzeSceneWithGemini(frame: frame, prompt: promptToUse)
        }
    }
    
    // MARK: - System 2: Gemini
    func analyzeSceneWithGemini(frame: ARFrame, prompt: String) async {
        guard !isGeminiProcessing else { return }
        isGeminiProcessing = true
        
        guard let uiImage = frame.capturedImage.toUIImage() else {
            isGeminiProcessing = false
            return
        }
        
        synthesizer.stopSpeaking(at: .immediate)
        await MainActor.run { self.debugLog = "Gemini: Thinking..." }
        
        do {
            let responseText = try await geminiAPI.generateContent(prompt: prompt, image: uiImage)
            await state.enrichObject(id: UUID(), description: responseText)
            await MainActor.run { self.debugLog = "Vue: \(responseText)" }
            speakResponse(responseText)
        } catch {
            await MainActor.run { self.debugLog = "Error: \(error.localizedDescription)" }
            speakResponse("Sorry, I couldn't analyze the scene.")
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
