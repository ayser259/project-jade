import Foundation
import Security

/// Confirms a provider API key is stored without exposing key material.
public struct LLMAPIKeyStatus: Sendable {
    public let addedAt: Date

    public init(addedAt: Date) {
        self.addedAt = addedAt
    }
}

public struct LLMKeychainOperationResult {
    public let success: Bool
    public let status: OSStatus
    public let message: String
    public let keyValue: String?
    
    public init(success: Bool, status: OSStatus, message: String, keyValue: String?) {
        self.success = success
        self.status = status
        self.message = message
        self.keyValue = keyValue
    }
}

public actor LLMSettingsStore {
    public static let shared = LLMSettingsStore(syncsToCloud: true)

    private let settingsFileName: String
    private let keychainService: String
    private let keychainAccount: String
    private let apiKeyAddedAtKey: String
    private let apiKeyMaskKey: String
    private let userDefaults: UserDefaults
    private let syncsToCloud: Bool

    private var settings: LLMSettings = .default
    private var didLoad = false

    public init(
        settingsFileName: String = "llm_settings.json",
        keychainService: String = "com.projectjade.llm",
        keychainAccount: String = "openai_api_key",
        userDefaults: UserDefaults = .standard,
        metadataNamespace: String = "default",
        syncsToCloud: Bool = false
    ) {
        self.syncsToCloud = syncsToCloud
        self.settingsFileName = settingsFileName
        self.keychainService = keychainService
        self.keychainAccount = keychainAccount
        self.userDefaults = userDefaults
        self.apiKeyAddedAtKey = "\(metadataNamespace).llm_api_key_added_at"
        self.apiKeyMaskKey = "\(metadataNamespace).llm_api_key_mask"
    }

    public func currentSettings() async -> LLMSettings {
        await ensureLoaded()
        return validatedSettings(settings)
    }

    public func updateSettings(_ newSettings: LLMSettings) async {
        await ensureLoaded()
        settings = validatedSettings(newSettings)
        await persistSettings()
    }

    public func hasAPIKey() -> Bool {
        let read = readAPIKeyResult()
        return read.success && !(read.keyValue?.isEmpty ?? true)
    }

    public func getAPIKey() -> String? {
        readAPIKeyResult().keyValue
    }

    public func saveAPIKey(_ apiKey: String) -> Bool {
        saveAPIKeyResult(apiKey).success
    }

    public func saveAPIKeyResult(_ apiKey: String) -> LLMKeychainOperationResult {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return LLMKeychainOperationResult(
                success: false,
                status: errSecParam,
                message: "API key cannot be empty.",
                keyValue: nil
            )
        }
        let write = writeSecret(trimmed)
        if write.success {
            userDefaults.set(Date(), forKey: apiKeyAddedAtKey)
            userDefaults.set(maskedKey(from: trimmed), forKey: apiKeyMaskKey)
            NotificationCenter.default.post(name: .llmAPIKeyChanged, object: nil)
        }
        return write
    }

    public func setAPIKey(_ apiKey: String) {
        _ = saveAPIKey(apiKey)
    }

    public func clearAPIKey() {
        _ = clearAPIKeyResult()
    }

    public func clearAPIKeyResult() -> LLMKeychainOperationResult {
        let delete = deleteSecret()
        userDefaults.removeObject(forKey: apiKeyAddedAtKey)
        userDefaults.removeObject(forKey: apiKeyMaskKey)
        NotificationCenter.default.post(name: .llmAPIKeyChanged, object: nil)
        return delete
    }

    public func apiKeyStatus() -> LLMAPIKeyStatus? {
        let read = readAPIKeyResult()
        guard read.success, let keyValue = read.keyValue, !keyValue.isEmpty else {
            return nil
        }

        if let addedAt = userDefaults.object(forKey: apiKeyAddedAtKey) as? Date {
            return LLMAPIKeyStatus(addedAt: addedAt)
        }

        // Self-heal metadata if key exists but added-at was missing.
        let repairedDate = Date()
        userDefaults.set(maskedKey(from: keyValue), forKey: apiKeyMaskKey)
        userDefaults.set(repairedDate, forKey: apiKeyAddedAtKey)
        return LLMAPIKeyStatus(addedAt: repairedDate)
    }

    public func invalidateAfterExternalFileChange() {
        didLoad = false
    }

    private func ensureLoaded() async {
        guard !didLoad else { return }
        didLoad = true
        if let loaded = await loadSettingsFromDisk() {
            settings = validatedSettings(loaded)
        }
    }

    private func loadSettingsFromDisk() async -> LLMSettings? {
        let url = appSupportURL().appendingPathComponent(settingsFileName)
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(LLMSettings.self, from: data)
    }

    private func persistSettings(syncToCloud: Bool = true) async {
        let url = appSupportURL().appendingPathComponent(settingsFileName)
        do {
            let data = try JSONEncoder().encode(settings)
            try data.write(to: url, options: .atomic)
        } catch {
            logError("Failed to persist LLM settings: \(error)", category: "Settings")
        }
        if syncToCloud, syncsToCloud, let data = SettingsCloudSync.stableEncode(settings) {
            await SettingsCloudSync.shared.localDidChange(.llmSettings, data: data)
        }
    }

    // MARK: - iCloud sync (model choices only; API keys stay in this device's keychain)

    func cloudData() async -> Data? {
        guard syncsToCloud else { return nil }
        await ensureLoaded()
        return SettingsCloudSync.stableEncode(settings)
    }

    func applyFromCloud(_ data: Data) async {
        guard syncsToCloud, let remote = try? JSONDecoder().decode(LLMSettings.self, from: data) else { return }
        await ensureLoaded()
        settings = validatedSettings(remote)
        await persistSettings(syncToCloud: false)
    }

    private func appSupportURL() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("ProjectJade", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    public func readAPIKeyResult() -> LLMKeychainOperationResult {
        let status: OSStatus
        let data: Data?
        if syncsToCloud {
            (status, data) = SyncedKeychain.read(service: keychainService, account: keychainAccount)
        } else {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var result: AnyObject?
            status = SecItemCopyMatching(query as CFDictionary, &result)
            data = result as? Data
        }
        guard status == errSecSuccess || data != nil, let data else {
            return LLMKeychainOperationResult(
                success: false,
                status: status,
                message: message(for: status, operation: "read"),
                keyValue: nil
            )
        }
        let key = String(data: data, encoding: .utf8)
        return LLMKeychainOperationResult(
            success: true,
            status: status,
            message: "API key is available.",
            keyValue: key
        )
    }

    private func writeSecret(_ value: String) -> LLMKeychainOperationResult {
        guard let data = value.data(using: .utf8) else {
            return LLMKeychainOperationResult(
                success: false,
                status: errSecParam,
                message: "Unable to encode API key.",
                keyValue: nil
            )
        }
        let status: OSStatus
        if syncsToCloud {
            status = SyncedKeychain.write(service: keychainService, account: keychainAccount, data: data)
        } else {
            _ = deleteSecret()
            let addQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
            ]
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        if status != errSecSuccess {
            logError("Failed to save LLM API key. OSStatus: \(status)", category: "Settings")
        }
        return LLMKeychainOperationResult(
            success: status == errSecSuccess,
            status: status,
            message: message(for: status, operation: "save"),
            keyValue: nil
        )
    }

    private func deleteSecret() -> LLMKeychainOperationResult {
        let status: OSStatus
        if syncsToCloud {
            status = SyncedKeychain.delete(service: keychainService, account: keychainAccount)
        } else {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount
            ]
            status = SecItemDelete(query as CFDictionary)
        }
        if status != errSecSuccess && status != errSecItemNotFound {
            logWarning("Failed to delete LLM API key. OSStatus: \(status)", category: "Settings")
        }
        return LLMKeychainOperationResult(
            success: status == errSecSuccess || status == errSecItemNotFound,
            status: status,
            message: message(for: status, operation: "delete"),
            keyValue: nil
        )
    }

    private func maskedKey(from value: String) -> String {
        guard value.count > 12 else {
            let safeSuffix = String(value.suffix(2))
            return "••••••••\(safeSuffix)"
        }
        let prefix = String(value.prefix(6))
        let suffix = String(value.suffix(4))
        return "\(prefix)••••••••\(suffix)"
    }

    private func validatedSettings(_ candidate: LLMSettings) -> LLMSettings {
        let cloudDefaults = LLMModelCatalog.defaults(for: candidate.provider)
        let briefDefaults = LLMModelCatalog.defaults(for: candidate.briefProvider)
        let storiesDefaults = LLMModelCatalog.defaults(for: candidate.storiesProvider)
        let quickReplyDefaults = LLMModelCatalog.defaults(for: candidate.quickReplyProvider)
        let defaultCandidate = canonicalModel(candidate.defaultModel, provider: candidate.provider)
        let initialPassCandidate = canonicalModel(candidate.initialPassModel, provider: candidate.provider)
        let proCandidate = canonicalModel(candidate.proModel, provider: candidate.provider)
        let briefCandidate = canonicalModel(candidate.briefModel, provider: candidate.briefProvider)
        let storiesCandidate = canonicalModel(candidate.storiesModel, provider: candidate.storiesProvider)
        let quickReplyCandidate = canonicalModel(candidate.quickReplyModel, provider: candidate.quickReplyProvider)

        let defaultModel = LLMModelCatalog.contains(defaultCandidate, provider: candidate.provider) ? defaultCandidate : cloudDefaults.defaultModel
        let initialPassModel = LLMModelCatalog.contains(initialPassCandidate, provider: candidate.provider) ? initialPassCandidate : cloudDefaults.initialPassModel
        let proModel = LLMModelCatalog.contains(proCandidate, provider: candidate.provider) ? proCandidate : cloudDefaults.proModel
        let briefModel = LLMModelCatalog.contains(briefCandidate, provider: candidate.briefProvider) ? briefCandidate : briefDefaults.defaultModel
        let storiesModel = LLMModelCatalog.contains(storiesCandidate, provider: candidate.storiesProvider) ? storiesCandidate : storiesDefaults.defaultModel
        let quickReplyModel = LLMModelCatalog.contains(quickReplyCandidate, provider: candidate.quickReplyProvider) ? quickReplyCandidate : quickReplyDefaults.defaultModel
        let briefProvider = LLMProvider.briefProviders.contains(candidate.briefProvider) ? candidate.briefProvider : .onDevice
        let storiesProvider = LLMProvider.briefProviders.contains(candidate.storiesProvider) ? candidate.storiesProvider : .onDevice
        let quickReplyProvider = LLMProvider.briefProviders.contains(candidate.quickReplyProvider) ? candidate.quickReplyProvider : .onDevice
        let provider = LLMProvider.cloudProviders.contains(candidate.provider) ? candidate.provider : .openAI
        return LLMSettings(
            provider: provider,
            briefProvider: briefProvider,
            storiesProvider: storiesProvider,
            quickReplyProvider: quickReplyProvider,
            defaultModel: defaultModel,
            initialPassModel: initialPassModel,
            proModel: proModel,
            briefModel: briefModel,
            storiesModel: storiesModel,
            quickReplyModel: quickReplyModel,
            useProModelForDeepAnalysis: candidate.useProModelForDeepAnalysis,
            requestTimeoutSeconds: candidate.requestTimeoutSeconds,
            maxRetries: candidate.maxRetries
        )
    }

    private func canonicalModel(_ model: String, provider: LLMProvider) -> String {
        LLMModelCatalog.canonicalModel(model, provider: provider)
    }

    private func message(for status: OSStatus, operation: String) -> String {
        switch status {
        case errSecSuccess:
            switch operation {
            case "save":
                return "API key saved successfully."
            case "delete":
                return "API key deleted successfully."
            case "read":
                return "API key is available."
            default:
                return "Operation succeeded."
            }
        case errSecItemNotFound:
            return operation == "read" ? "No API key is stored." : "API key was already removed."
        case errSecInteractionNotAllowed:
            return "Keychain access is currently unavailable. Unlock device and try again."
        case errSecAuthFailed:
            return "Authentication failed while accessing secure storage."
        case errSecParam:
            return "Invalid API key parameters."
        default:
            return "Keychain \(operation) failed (OSStatus: \(status))."
        }
    }
}

public extension Notification.Name {
    static let llmAPIKeyChanged = Notification.Name("LLMAPIKeyChanged")
}
