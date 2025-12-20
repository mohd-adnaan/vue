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

// MARK: - The API Manager
class GeminiAPI {
    private let apiKey: String
    
    // FIX: Using Experimental model to avoid "Quota Limit: 0" error
    private let modelName = "gemini-2.0-flash-exp"
    
    init(apiKey: String) {
        self.apiKey = apiKey
    }
    
    func generateContent(prompt: String, image: UIImage) async throws -> String {
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(modelName):generateContent?key=\(apiKey)"
        
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        
        // FIX: Resize image to 512px to ensure fast upload and low latency
        let resizedImage = image.resize(to: 512)
        guard let imageData = resizedImage.jpegData(compressionQuality: 0.5)?.base64EncodedString() else {
            throw URLError(.cannotDecodeContentData)
        }
        
        // Construct JSON Payload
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
            ]
        ]
        
        let jsonData = try JSONSerialization.data(withJSONObject: jsonBody)
        
        // Build Request
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = jsonData
        
        // Send
        let (data, response) = try await URLSession.shared.data(for: request)
        
        // Error Handling
        if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
            let errorText = String(data: data, encoding: .utf8) ?? "Unknown error"
            print("❌ Google API Error (\(httpResponse.statusCode)): \(errorText)")
            
            // Graceful handling for 429 (Too Many Requests)
            if httpResponse.statusCode == 429 {
                return "System busy (Quota). Please wait..."
            }
            
            if let apiErr = try? JSONDecoder().decode(GeminiResponse.self, from: data).error {
                return "API Error: \(apiErr.message)"
            }
            throw URLError(.badServerResponse)
        }
        
        // Decode Success
        let apiResponse = try JSONDecoder().decode(GeminiResponse.self, from: data)
        return apiResponse.candidates?.first?.content.parts.first?.text ?? "No description returned."
    }
}

// MARK: - Helper for resizing (Fixes the 'no member resize' error)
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
