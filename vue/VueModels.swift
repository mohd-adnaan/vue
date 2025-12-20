import Foundation
import ARKit
import simd

// MARK: - Data Models

struct VueObject: Identifiable, Sendable {
    let id: UUID
    var label: String
    var confidence: Float
    var worldPosition: SIMD3<Float>?
    var semanticDescription: String?
    var lastUpdated: Date
}

// MARK: - VueState Actor

actor VueState {
    private var detectedObjects: [UUID: VueObject] = [:]
    
    func updateObject(id: UUID, label: String, confidence: Float, position: SIMD3<Float>?) {
        if var existing = detectedObjects[id] {
            existing.lastUpdated = Date()
            
            if let newPos = position, let oldPos = existing.worldPosition {
                // Smoothing factor
                let t = SIMD3<Float>(repeating: 0.2)
                existing.worldPosition = simd_mix(oldPos, newPos, t)
            } else {
                existing.worldPosition = position ?? existing.worldPosition
            }
            detectedObjects[id] = existing
        } else {
            let newObj = VueObject(id: id, label: label, confidence: confidence, worldPosition: position, semanticDescription: nil, lastUpdated: Date())
            detectedObjects[id] = newObj
        }
    }
    
    func enrichObject(id: UUID, description: String) {
        // Simplified logic: attach to most recently updated object
        if let key = detectedObjects.values.sorted(by: { $0.lastUpdated > $1.lastUpdated }).first?.id {
             detectedObjects[key]?.semanticDescription = description
        }
    }
    
    func getNearestHazard(userPosition: SIMD3<Float>) -> VueObject? {
        return detectedObjects.values
            .filter { ["car", "bus", "truck"].contains($0.label) }
            .sorted {
                guard let p1 = $0.worldPosition, let p2 = $1.worldPosition else { return false }
                return simd_distance(p1, userPosition) < simd_distance(p2, userPosition)
            }
            .first
    }
}
