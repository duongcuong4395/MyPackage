//
//  AIModelListStore.swift
//  MyLibrary
//

import Foundation

// MARK: - Model List Persistence
/// Model lists kept in UserDefaults and shared by every model picker.
extension AIModelType {
    private static let customModelsKey = "ai_custom_models_v1"
    private static let availableModelsKey = "ai_available_models_v1"
    
    /// Models typed in by the user
    static func loadCustom() -> [AIModelType] { load(forKey: customModelsKey) }
    static func saveCustom(_ models: [AIModelType]) { save(models, forKey: customModelsKey) }
    
    /// Last list returned by the provider, shown while a new one loads
    static func loadAvailable() -> [AIModelType] { load(forKey: availableModelsKey) }
    static func saveAvailable(_ models: [AIModelType]) { save(models, forKey: availableModelsKey) }
    
    private static func load(forKey key: String) -> [AIModelType] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let models = try? JSONDecoder().decode([AIModelType].self, from: data)
        else { return [] }
        return models
    }
    
    private static func save(_ models: [AIModelType], forKey key: String) {
        guard let data = try? JSONEncoder().encode(models) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
