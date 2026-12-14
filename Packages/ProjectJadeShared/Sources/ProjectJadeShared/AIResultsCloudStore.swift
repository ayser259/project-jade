//
//  AIResultsCloudStore.swift
//  ProjectJadeShared
//
//  AI results shared across the user's devices through their private CloudKit database, so a
//  summary, smart reply, Feed card, sender digest or brief made on one device is reused on the
//  others instead of being generated (and paid for) again. Generation itself stays on-demand:
//  this only answers "has one of my devices already made this?" and stores what was made.
//
//  Records live in the user's own iCloud (private database); nothing is shared with anyone else.
//

import CloudKit
import CryptoKit
import Foundation

public enum AIResultKind: String, Sendable, CaseIterable {
    case emailSummary = "summary"
    case smartReplies = "replies"
    case feedStories = "feed"
    case senderDigest = "digest"
    case dailyBrief = "brief"

    /// Bump when a prompt change makes old results stale.
    var version: Int {
        switch self {
        case .dailyBrief: return 2
        default: return 1
        }
    }
}

public actor AIResultsCloudStore {
    public static let shared = AIResultsCloudStore()

    static let containerIdentifier = "iCloud.aysersHobbies.ProjectJade"
    private static let recordType = "AIResult"
    private static let lookupTimeout: Duration = .seconds(4)

    private var container: CKContainer?
    private var disabledUntil: Date?
    /// Misses this session, so a result that isn't there isn't asked for twice.
    private var knownMisses: Set<String> = []

    private init() {}

    // MARK: - Public

    /// A result one of the user's devices already made, if any. Returns nil quickly when offline,
    /// signed out of iCloud, or when the lookup takes longer than a few seconds.
    /// `fresh` skips this session's miss cache, for results another device may have saved since.
    public func fetch<T: Decodable & Sendable>(_ type: T.Type, kind: AIResultKind, key: String, fresh: Bool = false) async -> T? {
        guard let database = database() else { return nil }
        let name = Self.recordName(kind: kind, key: key)
        if !fresh, knownMisses.contains(name) { return nil }
        let id = CKRecord.ID(recordName: name)

        let data: Data? = await withTaskGroup(of: Data?.self) { group in
            group.addTask {
                guard let record = try? await database.record(for: id) else { return nil }
                return record["payload"] as? Data
            }
            group.addTask {
                try? await Task.sleep(for: Self.lookupTimeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let data, let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            knownMisses.insert(name)
            return nil
        }
        return decoded
    }

    /// Stores a result for the other devices. Fire and forget.
    public func save<T: Encodable & Sendable>(_ value: T, kind: AIResultKind, key: String) async {
        guard let database = database(), let data = try? JSONEncoder().encode(value) else { return }
        // CloudKit records cap at 1 MB; AI results are far smaller, but don't try past that.
        guard data.count < 900_000 else { return }
        let name = Self.recordName(kind: kind, key: key)
        knownMisses.remove(name)
        let record = CKRecord(recordType: Self.recordType, recordID: CKRecord.ID(recordName: name))
        record["kind"] = kind.rawValue as CKRecordValue
        record["payload"] = data as CKRecordValue
        record["createdAt"] = Date() as CKRecordValue
        do {
            _ = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys, atomically: false)
        } catch {
            handle(error)
        }
    }

    /// Saves a result only if no device has saved one for this key yet. When another device got there
    /// first, returns its copy (to use instead of ours), so every device settles on the same result.
    /// Returns nil when ours was saved, or when iCloud isn't reachable.
    public func saveIfAbsent<T: Codable & Sendable>(_ value: T, kind: AIResultKind, key: String) async -> T? {
        guard let database = database(), let data = try? JSONEncoder().encode(value), data.count < 900_000 else { return nil }
        let name = Self.recordName(kind: kind, key: key)
        knownMisses.remove(name)
        let record = CKRecord(recordType: Self.recordType, recordID: CKRecord.ID(recordName: name))
        record["kind"] = kind.rawValue as CKRecordValue
        record["payload"] = data as CKRecordValue
        record["createdAt"] = Date() as CKRecordValue
        do {
            // A brand-new record with `.ifServerRecordUnchanged` fails if the server already has one.
            let (results, _) = try await database.modifyRecords(
                saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false
            )
            if case .failure(let error) = results[record.recordID] {
                return Self.existing(T.self, from: error)
            }
            return nil
        } catch {
            if let existing = Self.existing(T.self, from: error) { return existing }
            handle(error)
            return nil
        }
    }

    private static func existing<T: Decodable>(_ type: T.Type, from error: Error) -> T? {
        guard let ck = error as? CKError, ck.code == .serverRecordChanged,
              let data = ck.serverRecord?["payload"] as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Private

    /// The record name is a hash, so ids and dates aren't readable in the record listing.
    static func recordName(kind: AIResultKind, key: String) -> String {
        let digest = SHA256.hash(data: Data("\(kind.rawValue)|v\(kind.version)|\(key)".utf8))
        return "\(kind.rawValue)-" + digest.map { String(format: "%02x", $0) }.joined()
    }

    private func database() -> CKDatabase? {
        if let disabledUntil, disabledUntil > Date() { return nil }
        guard Self.isUsable else { return nil }
        if container == nil {
            container = CKContainer(identifier: Self.containerIdentifier)
        }
        return container?.privateCloudDatabase
    }

    /// Off in unit tests (no entitlements there) and when no iCloud account is signed in.
    private static var isUsable: Bool {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return false }
        if NSClassFromString("XCTestCase") != nil { return false }
        return FileManager.default.ubiquityIdentityToken != nil
    }

    private func handle(_ error: Error) {
        guard let ck = error as? CKError else { return }
        switch ck.code {
        case .notAuthenticated, .permissionFailure, .badContainer, .missingEntitlement, .quotaExceeded:
            // Stop trying for a while instead of failing on every result.
            disabledUntil = Date().addingTimeInterval(30 * 60)
            logWarning("AI result sharing paused: \(ck.code)", category: "Sync")
        default:
            break
        }
    }
}
