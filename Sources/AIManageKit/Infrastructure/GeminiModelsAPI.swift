//
//  GeminiModelsAPI.swift
//  MyLibrary
//

import Foundation

// MARK: - Gemini Models API
/// Client for `GET /v1beta/models`, which the GoogleGenerativeAI SDK does not cover.
@available(iOS 15.0, macOS 12.0, *)
struct GeminiModelsAPI: Sendable {
    private static let endpoint = "https://generativelanguage.googleapis.com/v1beta/models"
    
    var session: URLSession = .shared
    var timeout: TimeInterval = 20
    
    /// Every model that can answer a text prompt, in the order the API returns them.
    func fetchTextModels(apiKey: String) async throws -> [AIModelType] {
        var models: [Model] = []
        var pageToken: String?
        
        repeat {
            let page = try await fetchPage(apiKey: apiKey, pageToken: pageToken)
            models += page.models ?? []
            pageToken = page.nextPageToken
        } while pageToken?.isEmpty == false
        
        return models.filter(\.isTextModel).map(\.modelType)
    }
    
    private func fetchPage(apiKey: String, pageToken: String?) async throws -> Page {
        guard var components = URLComponents(string: Self.endpoint) else {
            throw AIError.requestFailed("Invalid models URL")
        }
        components.queryItems = [URLQueryItem(name: "pageSize", value: "1000")]
        if let pageToken {
            components.queryItems?.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        guard let url = components.url else {
            throw AIError.requestFailed("Invalid models URL")
        }
        
        var request = URLRequest(url: url, timeoutInterval: timeout)
        // Sent as a header so the key never ends up in a logged URL
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw AIError.cancelled
            case .timedOut: throw AIError.timeout
            default: throw AIError.networkError(error.localizedDescription)
            }
        }
        
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard statusCode == 200 else {
            throw Self.error(statusCode: statusCode, data: data)
        }
        
        do {
            return try JSONDecoder().decode(Page.self, from: data)
        } catch {
            throw AIError.requestFailed("Unexpected models response")
        }
    }
    
    private static func error(statusCode: Int, data: Data) -> AIError {
        let body = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
        // An invalid key comes back as 400 with reason API_KEY_INVALID, not always 401
        let hasInvalidKeyReason = body?.details?.contains { $0.reason == "API_KEY_INVALID" } ?? false
        
        if hasInvalidKeyReason || statusCode == 401 || statusCode == 403 {
            return .invalidAPIKey
        }
        if statusCode == 429 {
            return .rateLimitExceeded
        }
        return .requestFailed(body?.message ?? "HTTP \(statusCode)")
    }
}

// MARK: - Response Types
@available(iOS 15.0, macOS 12.0, *)
extension GeminiModelsAPI {
    struct Page: Decodable {
        let models: [Model]?
        let nextPageToken: String?
    }
    
    struct Model: Decodable {
        let name: String
        let displayName: String?
        let description: String?
        let supportedGenerationMethods: [String]?
        
        /// The API reports `generateContent` for image, speech and agent models too and has no
        /// field for the output type, so those families are recognised by name.
        private static let nonTextFamilies = [
            "image", "banana", "tts", "lyria", "transcribe", "omni",
            "robotics", "computer-use", "deep-research", "antigravity"
        ]
        
        var identifier: String {
            name.hasPrefix("models/") ? String(name.dropFirst("models/".count)) : name
        }
        
        var isTextModel: Bool {
            guard supportedGenerationMethods?.contains("generateContent") == true else { return false }
            return !Self.nonTextFamilies.contains { identifier.contains($0) }
        }
        
        var modelType: AIModelType {
            // Many descriptions only repeat the display name
            AIModelType(
                identifier: identifier,
                displayName: displayName,
                description: description == displayName ? nil : description
            )
        }
    }
    
    struct ErrorBody: Decodable {
        struct Detail: Decodable { let reason: String? }
        struct Content: Decodable {
            let message: String?
            let details: [Detail]?
        }
        let error: Content
    }
}
