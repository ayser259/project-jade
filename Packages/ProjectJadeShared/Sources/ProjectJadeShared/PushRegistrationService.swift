//
//  PushRegistrationService.swift
//  ProjectJadeShared
//
//  Real-time mail via the Jade push relay (see PushRelay/). This device registers its APNs token
//  for each signed-in Gmail account, and keeps each account's Gmail watch alive (it lasts 7 days).
//  A push carries no mail content: it just wakes the app, which refreshes with its own sign-in.
//

import Foundation

@MainActor
public final class PushRegistrationService {
    public static let shared = PushRegistrationService()

    private let defaults = UserDefaults.standard
    private let tokenKey = "push.apnsToken"
    private let registeredKey = "push.registered.v1"      // [email: "token|date"]
    private let watchExpiryKey = "push.watchExpiry.v1"    // [email: Date]
    private var isSyncing = false

    nonisolated public static var isConfigured: Bool {
        !PushRelayConfig.relayURL.isEmpty && !PushRelayConfig.gmailTopic.isEmpty
    }

    private init() {}

    /// Called from the app delegate with the APNs token.
    public func didRegister(deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        if defaults.string(forKey: tokenKey) != hex {
            defaults.set(hex, forKey: tokenKey)
            defaults.removeObject(forKey: registeredKey)
        }
        Task { await syncAll() }
    }

    /// Registers this device for every account and renews Gmail watches that are close to expiring.
    /// Cheap to call often: each step is skipped when already done recently.
    public func syncAll() async {
        guard Self.isConfigured, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        let gmail = GmailAPIService.shared
        for account in gmail.getAllAccounts() {
            await renewWatchIfNeeded(account)
            await registerIfNeeded(account)
        }
    }

    /// Just signed in with Apple: re-register so the relay records the Apple ID on this device.
    public func appleIDDidLink() async {
        defaults.removeObject(forKey: registeredKey)
        await syncAll()
    }

    /// A background push arrived: refresh mail (which posts any banners and clears read ones).
    public func handlePush() async {
        _ = await DashboardDataManager.shared.refreshData(shouldSync: true)
    }

    // MARK: - Private

    private func registerIfNeeded(_ account: GmailAccount) async {
        guard let token = defaults.string(forKey: tokenKey) else { return }
        let email = account.email.lowercased()
        var registered = defaults.dictionary(forKey: registeredKey) as? [String: String] ?? [:]
        // Re-register weekly so a relay that lost its record recovers.
        if let entry = registered[email], entry.hasPrefix(token + "|"),
           let date = ISO8601DateFormatter().date(from: String(entry.dropFirst(token.count + 1))),
           Date().timeIntervalSince(date) < 7 * 86_400 {
            return
        }
        guard let url = URL(string: PushRelayConfig.relayURL + "/register") else { return }
        do {
            let accessToken = try await GmailAPIService.shared.getValidAccessToken(for: account)
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var body: [String: String] = [
                "deviceToken": token,
                "email": email,
                "platform": Self.platform,
                "bundleId": Bundle.main.bundleIdentifier ?? "",
                "environment": Self.apnsEnvironment,
            ]
            if let appleToken = AppleIDLinkStore.shared.consumeIdentityToken() {
                body["appleIdentityToken"] = appleToken
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (_, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                logWarning("Push relay registration refused for \(email)", category: "Notifications")
                return
            }
            registered[email] = token + "|" + ISO8601DateFormatter().string(from: Date())
            defaults.set(registered, forKey: registeredKey)
        } catch {
            logWarning("Push relay registration failed: \(error.localizedDescription)", category: "Notifications")
        }
    }

    private func renewWatchIfNeeded(_ account: GmailAccount) async {
        let email = account.email.lowercased()
        var expiries = defaults.dictionary(forKey: watchExpiryKey) as? [String: Date] ?? [:]
        if let expiry = expiries[email], expiry.timeIntervalSinceNow > 2 * 86_400 { return }
        do {
            let expiry = try await GmailAPIService.shared.watchInbox(for: account, topicName: PushRelayConfig.gmailTopic)
            expiries[email] = expiry
            defaults.set(expiries, forKey: watchExpiryKey)
        } catch {
            logWarning("Gmail watch failed for \(email): \(error.localizedDescription)", category: "Notifications")
        }
    }

    private static var platform: String {
        #if os(macOS)
        return "macos"
        #else
        return "ios"
        #endif
    }

    private static var apnsEnvironment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }
}

extension GmailAPIService {
    /// users.watch on INBOX: Gmail posts to the Pub/Sub topic on inbox changes. Returns when it expires.
    func watchInbox(for account: GmailAccount, topicName: String) async throws -> Date {
        let token = try await getValidAccessToken(for: account)
        var request = URLRequest(url: URL(string: "\(baseURL)/users/me/watch")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "topicName": topicName,
            "labelIds": ["INBOX"],
            "labelFilterBehavior": "INCLUDE",
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw GmailAPIError.apiError("watch failed: \(String(data: data, encoding: .utf8) ?? "")")
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let millis = Double(json?["expiration"] as? String ?? "") ?? 0
        return millis > 0 ? Date(timeIntervalSince1970: millis / 1000) : Date().addingTimeInterval(6 * 86_400)
    }
}
