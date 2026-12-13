//
//  SyncedKeychain.swift
//  ProjectJadeShared
//
//  API keys in iCloud Keychain, in an access group the Mac and iOS apps share, so a key
//  added on one device works on the others. Items saved before this (local-only, app's
//  own group) are still read and moved over the first time they're found.
//

import Foundation
import Security

enum SyncedKeychain {
    /// Suffix of the shared group; the full name is "<TeamID>.aysersHobbies.ProjectJade.shared".
    static let sharedGroupSuffix = "aysersHobbies.ProjectJade.shared"

    /// The shared access group, when the app's entitlements include it. Resolved once from the
    /// team prefix of the app's default access group.
    static let sharedAccessGroup: String? = {
        let probeService = "com.projectjade.keychain-probe"
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: probeService,
            kSecAttrAccount as String: "probe",
            kSecReturnAttributes as String: true,
        ]
        applyPlatformDefaults(&query)
        var result: AnyObject?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            var add = query
            add.removeValue(forKey: kSecReturnAttributes as String)
            add[kSecValueData as String] = Data()
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            _ = SecItemAdd(add as CFDictionary, nil)
            status = SecItemCopyMatching(query as CFDictionary, &result)
        }
        guard status == errSecSuccess,
              let attrs = result as? [String: Any],
              let defaultGroup = attrs[kSecAttrAccessGroup as String] as? String,
              let teamPrefix = defaultGroup.split(separator: ".").first else {
            return nil
        }
        let group = "\(teamPrefix).\(sharedGroupSuffix)"
        // Only use it if the entitlement allows it.
        var test: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: probeService,
            kSecAttrAccount as String: "group-probe",
            kSecAttrAccessGroup as String: group,
            kSecValueData as String: Data(),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        applyPlatformDefaults(&test)
        let addStatus = SecItemAdd(test as CFDictionary, nil)
        guard addStatus == errSecSuccess || addStatus == errSecDuplicateItem else {
            logInfo("Shared keychain group unavailable (\(addStatus)); API keys stay on this device", category: "Settings")
            return nil
        }
        return group
    }()

    private static func applyPlatformDefaults(_ query: inout [String: Any]) {
        #if os(macOS)
        // Synchronizable items and access groups need the data protection keychain on macOS.
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        applyPlatformDefaults(&query)
        return query
    }

    /// Reads the synced item; falls back to a pre-sync local item and migrates it.
    static func read(service: String, account: String) -> (status: OSStatus, data: Data?) {
        var query = baseQuery(service: service, account: account)
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        if let group = sharedAccessGroup { query[kSecAttrAccessGroup as String] = group }
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            return (status, data)
        }

        // Legacy: local item in the app's own group (and on macOS, possibly the file keychain).
        var legacy: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var legacyResult: AnyObject?
        var legacyStatus = SecItemCopyMatching(legacy as CFDictionary, &legacyResult)
        #if os(macOS)
        if legacyStatus != errSecSuccess {
            legacy[kSecUseDataProtectionKeychain as String] = true
            legacyStatus = SecItemCopyMatching(legacy as CFDictionary, &legacyResult)
        }
        #endif
        guard legacyStatus == errSecSuccess, let data = legacyResult as? Data else {
            return (status, nil)
        }
        if write(service: service, account: account, data: data) == errSecSuccess {
            deleteLegacy(service: service, account: account)
        }
        return (legacyStatus, data)
    }

    @discardableResult
    static func write(service: String, account: String, data: Data) -> OSStatus {
        delete(service: service, account: account, includingLegacy: false)
        var add = baseQuery(service: service, account: account)
        add[kSecAttrSynchronizable as String] = true
        if let group = sharedAccessGroup { add[kSecAttrAccessGroup as String] = group }
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        var status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess {
            // iCloud Keychain off or unsigned build: keep a local copy so the key still works here.
            add[kSecAttrSynchronizable as String] = false
            add.removeValue(forKey: kSecAttrAccessGroup as String)
            status = SecItemAdd(add as CFDictionary, nil)
        }
        return status
    }

    @discardableResult
    static func delete(service: String, account: String, includingLegacy: Bool = true) -> OSStatus {
        var query = baseQuery(service: service, account: account)
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        let status = SecItemDelete(query as CFDictionary)
        if includingLegacy { deleteLegacy(service: service, account: account) }
        return status
    }

    private static func deleteLegacy(service: String, account: String) {
        let legacy: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(legacy as CFDictionary)
    }
}
