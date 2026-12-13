// JarvisActivity.swift — JarvisKit 1.0
// Compiles under Swift 5 and 6 language modes, including MainActor default isolation.
//
// The single source lives in ayser259/jarvis (JarvisKit/Sources/JarvisKit). Apps vendor
// this one file; re-copy it from there instead of editing a copy.
//
// What it does: records what happened in a stone app as small JSON lines in a shared
// iCloud Documents container (iCloud.aysersHobbies.jarvis), so the Jarvis daemon on the
// Mac can read activity from every device without any Swift of its own:
//
//   ~/Library/Mobile Documents/iCloud~aysersHobbies~jarvis/Documents/
//     activity/<app>/<device-id>-<yyyy-MM>.jsonl   one line per event (each device writes its own file,
//                                                 so iCloud never has to merge)
//     state/<app>/<device-id>.json                 latest snapshot: last opened/synced, counts
//
// Usage (needs the iCloud entitlement for iCloud.aysersHobbies.jarvis with CloudDocuments):
//
//   JarvisActivity.configure(app: "quartz")          // once, at launch; also records every
//                                                     // time the app comes to the foreground
//   JarvisActivity.opened()                           // only needed for custom "opened" moments
//   JarvisActivity.log("event.created", detail: "Trip to Lisbon")
//   JarvisActivity.synced()                           // a sync finished
//   JarvisActivity.setCounts(["events": 12])          // optional totals for the dashboard
//
// Privacy: `detail` lands in iCloud and is shown by Jarvis (and its MCP server, masked).
// Keep it to a short title. Never put amounts, account numbers or message bodies in it.
//
// Every call is fire-and-forget on a background queue and never throws: if iCloud is
// off or the entitlement is missing, logging silently does nothing.

import Foundation

#if canImport(UIKit)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

nonisolated public enum JarvisActivity {
    public static let containerID = "iCloud.aysersHobbies.jarvis"
    public static let schemaVersion = 1

    private static let queue = DispatchQueue(label: "jarvis.activity", qos: .utility)
    nonisolated(unsafe) private static var app: String = Bundle.main.bundleIdentifier ?? "unknown"
    nonisolated(unsafe) private static var rootOverride: URL?
    nonisolated(unsafe) private static var cachedRoot: URL??
    nonisolated(unsafe) private static var state = Snapshot()
    nonisolated(unsafe) private static var lastOpenedLog: Date?
    nonisolated(unsafe) private static var lastSyncedLog: Date?
    nonisolated(unsafe) private static var foregroundObserver: NSObjectProtocol?

    nonisolated struct Snapshot: Codable, Sendable {
        var app = ""
        var device = ""
        var deviceName = ""
        var platform = ""
        var appVersion = ""
        var lastOpened: String?
        var lastSynced: String?
        var lastEvent: String?
        var lastEventAt: String?
        var counts: [String: Int] = [:]
        var updated = ""
    }

    nonisolated struct Event: Codable, Sendable {
        let v: Int
        let ts: String
        let app: String
        let device: String
        let platform: String
        let event: String
        let detail: String?
        let counts: [String: Int]?
    }

    // MARK: - Public API

    /// Call once at launch. `app` is the short name Jarvis knows the app by ("quartz", "slate", ...).
    /// `root` overrides the iCloud container (tests, or a local folder during development).
    @MainActor
    public static func configure(app: String, root: URL? = nil, trackForeground: Bool = true) {
        let platform = currentPlatform()
        let name = currentDeviceName()
        if trackForeground, foregroundObserver == nil, let note = becameActive {
            foregroundObserver = NotificationCenter.default.addObserver(forName: note, object: nil, queue: nil) { _ in
                opened()
            }
        }
        queue.async {
            self.platform = platform
            self.deviceName = name
            self.app = app
            self.rootOverride = root
            self.cachedRoot = nil
            self.state = loadSnapshot() ?? Snapshot()
        }
    }

    /// Record that the app came to the foreground. Repeats within 10 minutes are folded together.
    public static func opened() {
        queue.async {
            let now = Date()
            state.lastOpened = iso(now)
            if let last = lastOpenedLog, now.timeIntervalSince(last) < 600 {
                saveSnapshot()
                return
            }
            lastOpenedLog = now
            append(event: "app.opened", detail: nil, counts: nil, at: now)
        }
    }

    /// Record that the app finished syncing (CloudKit, iCloud files, a server, ...).
    /// Repeats within 10 minutes only update the "last synced" time.
    public static func synced(detail: String? = nil) {
        queue.async {
            let now = Date()
            state.lastSynced = iso(now)
            if let last = lastSyncedLog, now.timeIntervalSince(last) < 600 {
                saveSnapshot()
                return
            }
            lastSyncedLog = now
            append(event: "app.synced", detail: detail, counts: nil, at: now)
        }
    }

    /// Record a meaningful action, e.g. "recording.summarized". Names are `noun.verb`.
    public static func log(_ event: String, detail: String? = nil, counts: [String: Int]? = nil) {
        queue.async {
            append(event: event, detail: detail.map { String($0.prefix(140)) }, counts: counts, at: Date())
        }
    }

    /// Replace the totals shown on the Jarvis dashboard, e.g. ["recordings": 42]. Doesn't add an event.
    public static func setCounts(_ counts: [String: Int]) {
        queue.async {
            state.counts = counts
            saveSnapshot()
        }
    }

    /// Wait for queued writes (tests, or before the app is suspended).
    public static func flush() {
        queue.sync {}
    }

    // MARK: - Internals

    @MainActor
    private static var becameActive: Notification.Name? {
        #if os(macOS)
        return NSApplication.didBecomeActiveNotification
        #elseif canImport(UIKit) && !os(watchOS)
        return UIApplication.didBecomeActiveNotification
        #else
        return nil
        #endif
    }

    static func root() -> URL? {
        if let o = rootOverride { return o }
        if let cached = cachedRoot { return cached }
        // Must not run on the main thread; we're on `queue`.
        let url = FileManager.default.url(forUbiquityContainerIdentifier: containerID)?
            .appendingPathComponent("Documents", isDirectory: true)
        cachedRoot = .some(url)
        return url
    }

    static var deviceID: String {
        let key = "jarvis.activity.deviceID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    nonisolated(unsafe) static var platform = "unknown"
    nonisolated(unsafe) static var deviceName = "unknown"

    @MainActor
    static func currentPlatform() -> String {
        #if os(macOS)
        return "macOS"
        #elseif os(watchOS)
        return "watchOS"
        #elseif os(visionOS)
        return "visionOS"
        #elseif os(iOS)
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        #else
        return "unknown"
        #endif
    }

    @MainActor
    static func currentDeviceName() -> String {
        #if os(macOS)
        return Host.current().localizedName ?? "Mac"
        #elseif canImport(UIKit) && !os(watchOS)
        return UIDevice.current.model
        #else
        return currentPlatform()
        #endif
    }

    nonisolated(unsafe) private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func iso(_ d: Date) -> String { isoFormatter.string(from: d) }

    private static func month(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM"
        return f.string(from: d)
    }

    private static func append(event: String, detail: String?, counts: [String: Int]?, at date: Date) {
        guard let root = root() else { return }
        let e = Event(v: schemaVersion, ts: iso(date), app: app, device: deviceID, platform: platform,
                      event: event, detail: detail, counts: counts)
        guard var line = try? JSONEncoder().encode(e) else { return }
        line.append(0x0A)
        let dir = root.appendingPathComponent("activity/\(app)", isDirectory: true)
        let file = dir.appendingPathComponent("\(deviceID)-\(month(date)).jsonl")
        coordinatedWrite(to: file, in: dir) { url in
            if let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: line)
            } else {
                try? line.write(to: url, options: .atomic)
            }
        }
        if let counts { state.counts.merge(counts) { _, new in new } }
        state.lastEvent = event
        state.lastEventAt = iso(date)
        saveSnapshot()
    }

    private static func snapshotURL() -> URL? {
        root()?.appendingPathComponent("state/\(app)/\(deviceID).json")
    }

    private static func loadSnapshot() -> Snapshot? {
        guard let url = snapshotURL(), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    private static func saveSnapshot() {
        guard let url = snapshotURL() else { return }
        state.app = app
        state.device = deviceID
        state.deviceName = deviceName
        state.platform = platform
        state.appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
        state.updated = iso(Date())
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(state) else { return }
        coordinatedWrite(to: url, in: url.deletingLastPathComponent()) { target in
            try? data.write(to: target, options: .atomic)
        }
    }

    private static func coordinatedWrite(to url: URL, in dir: URL, _ body: (URL) -> Void) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var error: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: [], error: &error) { body($0) }
    }
}
