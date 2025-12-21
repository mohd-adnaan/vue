import Foundation
import UIKit

// MARK: - API Response Models
struct GeminiResponse: Decodable {
    let candidates: [Candidate]?
    let error: APIError?
}

struct APIError: Decodable {
    let code: Int
    let message: String
}

struct Candidate: Decodable {
    let content: Content
}

struct Content: Codable {
    let parts: [Part]
}

struct Part: Codable {
    let text: String?
}

// MARK: - The API Manager with Rate Limiting
class GeminiAPI {
    private let apiKey: String
    
    // FIX: Use correct model name for v1beta API
    // gemini-1.5-flash is not available, use gemini-pro-vision or experimental
    private let modelName = "gemini-1.5-pro-latest"
    
    // Rate limiting properties
    private var lastRequestTime: Date?
    private let minimumRequestInterval: TimeInterval = 3.0 // 3 seconds between requests
    private var requestTimestamps: [Date] = []
    private let maxRequestsPerMinute: Int = 15
    private var consecutiveErrors: Int = 0
    
    init(apiKey: String) {
        self.apiKey = apiKey
    }
    
    // Check if we can make a request
    private func canMakeRequest() -> (canProceed: Bool, waitTime: TimeInterval) {
        let now = Date()
        
        // Clean old timestamps (older than 1 minute)
        requestTimestamps = requestTimestamps.filter { now.timeIntervalSince($0) < 60 }
        
        // Check requests per minute
        if requestTimestamps.count >= maxRequestsPerMinute {
            if let oldestRequest = requestTimestamps.first {
                let waitTime = 60 - now.timeIntervalSince(oldestRequest)
                return (false, max(0, waitTime))
            }
        }
        
        // Check minimum interval
        if let lastRequest = lastRequestTime {
            let timeSinceLastRequest = now.timeIntervalSince(lastRequest)
            if timeSinceLastRequest < minimumRequestInterval {
                return (false, minimumRequestInterval - timeSinceLastRequest)
            }
        }
        
        // Exponential backoff if there are consecutive errors
        if consecutiveErrors > 0 {
            let backoffTime = min(pow(2.0, Double(consecutiveErrors)), 30.0) // Max 30 seconds
            if let lastRequest = lastRequestTime {
                let timeSinceLastRequest = now.timeIntervalSince(lastRequest)
                if timeSinceLastRequest < backoffTime {
                    return (false, backoffTime - timeSinceLastRequest)
                }
            }
        }
        
        return (true, 0)
    }
    
    func generateContent(prompt: String, image: UIImage) async throws -> String {
        // Check rate limits
        let rateCheck = canMakeRequest()
        if !rateCheck.canProceed {
            let waitSeconds = Int(ceil(rateCheck.waitTime))
            throw NSError(
                domain: "GeminiAPI",
                code: 429,
                userInfo: [NSLocalizedDescriptionKey: "Rate limit reached. Please wait \(waitSeconds) seconds."]
            )
        }
        
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(modelName):generateContent?key=\(apiKey)"
        
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        
        // Resize image aggressively to reduce bandwidth and processing time
        let resizedImage = image.resize(to: 384)
        guard let imageData = resizedImage.jpegData(compressionQuality: 0.4)?.base64EncodedString() else {
            throw URLError(.cannotDecodeContentData)
        }
        
        // Construct JSON Payload with generation config to limit tokens
        let jsonBody: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": prompt],
                        [
                            "inline_data": [
                                "mime_type": "image/jpeg",
                                "data": imageData
                            ]
                        ]
                    ]
                ]
            ],
            "generationConfig": [
                "maxOutputTokens": 150, // Reduced from 200
                "temperature": 0.4,
                "topP": 0.8,
                "topK": 40
            ]
        ]
        
        let jsonData = try JSONSerialization.data(withJSONObject: jsonBody)
        
        // Build Request
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = jsonData
        request.timeoutInterval = 15
        
        // Update rate limiting tracking
        let now = Date()
        lastRequestTime = now
        requestTimestamps.append(now)
        
        do {
            // Send request
            let (data, response) = try await URLSession.shared.data(for: request)
            
            // Error Handling
            if let httpResponse = response as? HTTPURLResponse {
                if httpResponse.statusCode != 200 {
                    consecutiveErrors += 1
                    let errorText = String(data: data, encoding: .utf8) ?? "Unknown error"
                    print("❌ Google API Error (\(httpResponse.statusCode)): \(errorText)")
                    
                    // Handle specific error codes
                    switch httpResponse.statusCode {
                    case 429:
                        return "⏸️ Too many requests. Please wait a moment."
                    case 400:
                        return "⚠️ Invalid request. Try a simpler query."
                    case 403:
                        return "🔒 API access denied. Check API key."
                    case 404:
                        return "⚠️ Model not available. Check API configuration."
                    case 500, 503:
                        return "⚡ Service temporarily unavailable."
                    default:
                        if let apiErr = try? JSONDecoder().decode(GeminiResponse.self, from: data).error {
                            return "❌ \(apiErr.message)"
                        }
                    }
                    
                    throw URLError(.badServerResponse)
                }
            }
            
            // Decode Success
            let apiResponse = try JSONDecoder().decode(GeminiResponse.self, from: data)
            consecutiveErrors = 0 // Reset on success
            
            return apiResponse.candidates?.first?.content.parts.first?.text ?? "No description available."
            
        } catch {
            consecutiveErrors += 1
            throw error
        }
    }
    
    // Get current rate limit status for UI display
    func getRateLimitStatus() -> String {
        let now = Date()
        let recentRequests = requestTimestamps.filter { now.timeIntervalSince($0) < 60 }
        let remaining = maxRequestsPerMinute - recentRequests.count
        return "Quota: \(remaining)/\(maxRequestsPerMinute)"
    }
}

// MARK: - Helper for resizing
extension UIImage {
    func resize(to maxDimension: CGFloat) -> UIImage {
        let aspectRatio = size.width / size.height
        var newSize: CGSize
        if size.width > size.height {
            newSize = CGSize(width: maxDimension, height: maxDimension / aspectRatio)
        } else {
            newSize = CGSize(width: maxDimension * aspectRatio, height: maxDimension)
        }
        
        let renderer = UIGraphicsImageRenderer(size: newSize)
        return renderer.image { _ in
            self.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
