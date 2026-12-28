//
//  GeminiAIService.swift
//  MyLibrary
//
//  Created by Macbook on 15/11/25.
//

import Foundation
@preconcurrency import GoogleGenerativeAI

@available(iOS 15.0, *)
// MARK: - Gemini AI Service Implementation
public actor GeminiAIService: AIServiceProtocol {
    private let configuration: AIConfiguration
    private let retryStrategy: RetryStrategy
    private let contentAPI = GeminiContentAPI()
    
    public init(
        configuration: AIConfiguration = .default,
        retryStrategy: RetryStrategy = .exponentialBackoff(maxAttempts: 3)
    ) {
        self.configuration = configuration
        self.retryStrategy = retryStrategy
    }
    
    // MARK: - Send Request
    public func sendRequest(_ request: AIRequest, apiKey: String) async throws -> AIResponse {
        let contentAPI = contentAPI
        var attempt = 0
        
        while retryStrategy.shouldRetry(attempt: attempt) {
            do {
                return try await withTimeout(seconds: request.configuration.timeout) {
                    try await contentAPI.generate(request, apiKey: apiKey)
                }
            } catch let failure as GeminiFailure {
                attempt += 1
                
                // Asking again only helps when the failure may pass, and uses up quota when it does not
                guard failure.isTemporary, retryStrategy.shouldRetry(attempt: attempt) else {
                    throw failure.error
                }
                await retryStrategy.delay(for: attempt)
            } catch {
                throw mapError(error)
            }
        }
        
        throw AIError.unknown("Request failed after retries")
    }
    
    // MARK: - Streaming Request
    /// The request stops when the reader stops: cancel the reading task or drop the stream.
    nonisolated public func sendStreamingRequest(_ request: AIRequest, apiKey: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await contentAPI.stream(request, apiKey: apiKey) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: mapError(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    
    // MARK: - Validate API Key
    public func validateAPIKey(_ key: String) async throws -> Bool {
        let testRequest = AIRequest(
            prompt: "Say 'OK'",
            configuration: AIConfiguration(maxOutputTokens: 10, timeout: 10, retryAttempts: 1)
        )
        
        do {
            _ = try await sendRequest(testRequest, apiKey: key)
            return true
        } catch {
            throw mapError(error)
        }
    }
    
    // MARK: - Count Tokens
    public func countTokens(_ prompt: String, apiKey: String) async throws -> Int {
        let model = GenerativeModel(name: configuration.model.identifier, apiKey: apiKey)
        let response = try await model.countTokens(prompt)
        return response.totalTokens
    }
    
    // MARK: - List Models
    public func listModels(apiKey: String) async throws -> [AIModelType] {
        try await GeminiModelsAPI().fetchTextModels(apiKey: apiKey)
    }
    
    // MARK: - Private Helpers
    nonisolated private func mapError(_ error: Error) -> AIError {
        if let failure = error as? GeminiFailure { return failure.error }
        return error as? AIError ?? GeminiFailure(transportError: error).error
    }
    
    nonisolated private func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @Sendable @escaping () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw AIError.timeout
            }
            
            guard let result = try await group.next() else {
                throw AIError.unknown("Task group returned nil")
            }
            
            group.cancelAll()
            return result
        }
    }
}
