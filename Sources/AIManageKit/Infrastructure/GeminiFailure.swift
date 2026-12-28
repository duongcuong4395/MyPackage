//
//  GeminiFailure.swift
//  MyLibrary
//

import Foundation

// MARK: - Gemini Failure
/// Why a Gemini request failed, and whether sending it again could help.
@available(iOS 15.0, macOS 12.0, *)
struct GeminiFailure: Error {
    let error: AIError
    var isTemporary = false
}

@available(iOS 15.0, macOS 12.0, *)
extension GeminiFailure {
    init(statusCode: Int, body: Data) {
        let content = (try? JSONDecoder().decode(GeminiErrorBody.self, from: body))?.error
        // An invalid key comes back as 400 with reason API_KEY_INVALID, not always 401
        let hasInvalidKeyReason = content?.details?.contains { $0.reason == "API_KEY_INVALID" } ?? false
        
        if hasInvalidKeyReason || statusCode == 401 || statusCode == 403 {
            self.init(error: .invalidAPIKey)
        } else if statusCode == 429 {
            self.init(error: .rateLimitExceeded)
        } else {
            self.init(
                error: .requestFailed(content?.message ?? "HTTP \(statusCode)"),
                isTemporary: statusCode >= 500
            )
        }
    }
    
    init(transportError error: Error) {
        if error is CancellationError {
            self.init(error: .cancelled)
            return
        }
        guard let urlError = error as? URLError else {
            self.init(error: .unknown(error.localizedDescription))
            return
        }
        switch urlError.code {
        case .cancelled: self.init(error: .cancelled)
        case .timedOut: self.init(error: .timeout)
        default: self.init(error: .networkError(urlError.localizedDescription), isTemporary: true)
        }
    }
}

// MARK: - Error Body
struct GeminiErrorBody: Decodable {
    struct Detail: Decodable { let reason: String? }
    struct Content: Decodable {
        let code: Int?
        let message: String?
        let details: [Detail]?
    }
    let error: Content
}
