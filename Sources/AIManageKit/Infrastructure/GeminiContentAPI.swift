//
//  GeminiContentAPI.swift
//  MyLibrary
//

import Foundation

#if canImport(UIKit)
import UIKit
#endif

// MARK: - Gemini Content API
/// Client for `generateContent` and `streamGenerateContent`.
///
/// Replaces the GoogleGenerativeAI SDK for these calls, because the SDK hides why a request
/// failed behind an internal type and keeps a stream downloading after its reader is gone.
@available(iOS 15.0, macOS 12.0, *)
struct GeminiContentAPI: Sendable {
    private static let baseURL = "https://generativelanguage.googleapis.com/v1beta/"
    
    var session: URLSession = .shared
    var timeout: TimeInterval = 300
    
    func generate(_ request: AIRequest, apiKey: String) async throws -> AIResponse {
        let urlRequest = try makeURLRequest(for: request, method: "generateContent", apiKey: apiKey)
        
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: urlRequest)
        } catch {
            throw GeminiFailure(transportError: error)
        }
        try Self.checkStatus(of: response, body: data)
        
        let reply = try Self.decodeReply(data)
        try reply.throwIfBlocked()
        let text = reply.text
        // A cut-off answer is still an answer here: the caller can see it in `finishReason`
        if reply.finishReason != "MAX_TOKENS" || text.isEmpty {
            try reply.throwIfStoppedEarly()
        }
        guard !text.isEmpty else {
            throw GeminiFailure(error: .requestFailed("Empty response"))
        }
        return AIResponse(text: text, finishReason: reply.finishReason == "MAX_TOKENS" ? .maxTokens : .stop)
    }
    
    /// Calls `onText` for every piece of the answer. Cancelling the calling task closes the connection.
    func stream(_ request: AIRequest, apiKey: String, onText: (String) -> Void) async throws {
        let urlRequest = try makeURLRequest(for: request, method: "streamGenerateContent", query: "alt=sse", apiKey: apiKey)
        
        do {
            let (bytes, response) = try await session.bytes(for: urlRequest)
            
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                var body = Data()
                for try await byte in bytes { body.append(byte) }
                try Self.checkStatus(of: response, body: body)
                return
            }
            
            // An error raised after the stream has started comes as plain JSON, not as an event
            var otherLines = ""
            for try await line in bytes.lines {
                guard line.hasPrefix("data:") else {
                    otherLines += line
                    continue
                }
                let reply = try Self.decodeReply(Data(line.dropFirst("data:".count).utf8))
                try reply.throwIfBlocked()
                if !reply.text.isEmpty {
                    onText(reply.text)
                }
                try reply.throwIfStoppedEarly()
            }
            
            if !otherLines.isEmpty {
                _ = try Self.decodeReply(Data(otherLines.utf8))
            }
        } catch let failure as GeminiFailure {
            throw failure
        } catch {
            throw GeminiFailure(transportError: error)
        }
    }
    
    // MARK: - Request
    private func makeURLRequest(
        for request: AIRequest,
        method: String,
        query: String? = nil,
        apiKey: String
    ) throws -> URLRequest {
        let identifier = request.configuration.model.identifier
        let model = identifier.contains("/") ? identifier : "models/\(identifier)"
        
        guard let path = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: Self.baseURL + path + ":" + method + (query.map { "?" + $0 } ?? "")) else {
            throw GeminiFailure(error: .requestFailed("Invalid model name: \(identifier)"))
        }
        
        var urlRequest = URLRequest(url: url, timeoutInterval: timeout)
        urlRequest.httpMethod = "POST"
        // Sent as a header so the key never ends up in a logged URL
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONEncoder().encode(Self.body(for: request))
        return urlRequest
    }
    
    private static func body(for request: AIRequest) throws -> Body {
        var parts = [Body.Part(text: request.prompt)]
        if let image = request.image {
            parts.append(Body.Part(inlineData: .init(mimeType: "image/jpeg", data: try jpeg(from: image))))
        }
        
        let config = request.configuration
        return Body(
            contents: [.init(role: "user", parts: parts)],
            generationConfig: .init(
                temperature: config.temperature,
                topP: config.topP,
                topK: config.topK,
                maxOutputTokens: config.maxOutputTokens,
                responseMimeType: "text/plain"
            ),
            safetySettings: config.safetySettings.map {
                .init(category: $0.category.geminiName, threshold: $0.threshold.geminiName)
            }
        )
    }
    
    private static func jpeg(from data: Data) throws -> Data {
        #if canImport(UIKit)
        guard let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.8) else {
            throw GeminiFailure(error: .requestFailed("Invalid image data"))
        }
        return jpeg
        #else
        throw GeminiFailure(error: .requestFailed("Image processing not supported on this platform"))
        #endif
    }
    
    // MARK: - Response
    private static func checkStatus(of response: URLResponse, body: Data) throws {
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard statusCode == 200 else {
            throw GeminiFailure(statusCode: statusCode, body: body)
        }
    }
    
    private static func decodeReply(_ data: Data) throws -> Reply {
        let decoder = JSONDecoder()
        if let failure = try? decoder.decode(GeminiErrorBody.self, from: data) {
            throw GeminiFailure(statusCode: failure.error.code ?? 0, body: data)
        }
        do {
            return try decoder.decode(Reply.self, from: data)
        } catch {
            throw GeminiFailure(error: .requestFailed("Unexpected response from Gemini"))
        }
    }
}

// MARK: - Request and Response Types
@available(iOS 15.0, macOS 12.0, *)
extension GeminiContentAPI {
    struct Body: Encodable {
        struct Content: Encodable {
            let role: String
            let parts: [Part]
        }
        struct Part: Encodable {
            var text: String?
            var inlineData: InlineData?
        }
        struct InlineData: Encodable {
            let mimeType: String
            let data: Data
        }
        struct GenerationConfig: Encodable {
            let temperature: Float
            let topP: Float
            let topK: Int
            let maxOutputTokens: Int
            let responseMimeType: String
        }
        struct SafetySetting: Encodable {
            let category: String
            let threshold: String
        }
        let contents: [Content]
        let generationConfig: GenerationConfig
        let safetySettings: [SafetySetting]
    }
    
    struct Reply: Decodable {
        struct Candidate: Decodable {
            let content: Content?
            let finishReason: String?
        }
        struct Content: Decodable { let parts: [Part]? }
        struct Part: Decodable { let text: String? }
        struct PromptFeedback: Decodable { let blockReason: String? }
        
        let candidates: [Candidate]?
        let promptFeedback: PromptFeedback?
        
        var text: String {
            (candidates?.first?.content?.parts ?? []).compactMap(\.text).joined()
        }
        
        var finishReason: String? { candidates?.first?.finishReason }
        
        func throwIfBlocked() throws {
            if promptFeedback?.blockReason != nil {
                throw GeminiFailure(error: .contentFiltered)
            }
        }
        
        func throwIfStoppedEarly() throws {
            switch finishReason {
            case nil, "STOP", "FINISH_REASON_UNSPECIFIED":
                return
            case "MAX_TOKENS":
                throw GeminiFailure(error: .requestFailed("The answer was cut off because it reached the output limit."))
            case "SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII":
                throw GeminiFailure(error: .contentFiltered)
            case let reason?:
                throw GeminiFailure(error: .requestFailed("Gemini stopped early (\(reason))."))
            }
        }
    }
}

private extension AISafetySetting.SafetyCategory {
    var geminiName: String {
        switch self {
        case .harassment: return "HARM_CATEGORY_HARASSMENT"
        case .hateSpeech: return "HARM_CATEGORY_HATE_SPEECH"
        case .sexuallyExplicit: return "HARM_CATEGORY_SEXUALLY_EXPLICIT"
        case .dangerousContent: return "HARM_CATEGORY_DANGEROUS_CONTENT"
        }
    }
}

private extension AISafetySetting.SafetyThreshold {
    var geminiName: String {
        switch self {
        case .blockNone: return "BLOCK_NONE"
        case .blockLowAndAbove: return "BLOCK_LOW_AND_ABOVE"
        case .blockMediumAndAbove: return "BLOCK_MEDIUM_AND_ABOVE"
        case .blockHighOnly: return "BLOCK_ONLY_HIGH"
        }
    }
}
