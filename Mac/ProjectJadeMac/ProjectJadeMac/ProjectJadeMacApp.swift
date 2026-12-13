//
//  ProjectJadeMacApp.swift
//  ProjectJadeMac
//

import SwiftUI
import GoogleSignIn
import ProjectJadeShared

struct MacAppEnvironment {
    let gmailService: GmailServiceProtocol
    let emailCache: EmailCacheProtocol
    let dashboardCache: DashboardCacheProtocol

    static let live = MacAppEnvironment(
        gmailService: GmailAPIService.shared,
        emailCache: EmailCache.shared,
        dashboardCache: DashboardCache.shared
    )
}

/// Real-time mail: registers for remote notifications once the push relay is set up.
final class MacPushAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if PushRegistrationService.isConfigured {
            NSApplication.shared.registerForRemoteNotifications()
        }
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushRegistrationService.shared.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        logWarning("Remote notification registration failed: \(error.localizedDescription)", category: "Notifications")
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        Task { await PushRegistrationService.shared.handlePush() }
    }
}

@main
struct ProjectJadeMacApp: App {
    @NSApplicationDelegateAdaptor(MacPushAppDelegate.self) private var pushDelegate
    @StateObject private var authManager: AuthManager
    @StateObject private var appearanceSettings = AppearanceSettingsStore.shared

    init() {
        let environment = MacAppEnvironment.live
        _authManager = StateObject(
            wrappedValue: AuthManager(
                gmailService: environment.gmailService,
                emailCache: environment.emailCache,
                dashboardCache: environment.dashboardCache
            )
        )

        let clientID = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "GOOGLE_CLIENT_ID") as? String
        if let clientID, !clientID.isEmpty {
            GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
            logSuccess("Google Sign-In configured for macOS", category: "Auth")
        } else {
            logWarning("GIDClientID missing - add Info.plist keys", category: "Auth")
        }
    }

    /// macOS has no background app refresh; while Jade is running, check mail every 15 minutes when notifications are on.
    /// `refreshData` hands the result to `MailNotificationService`, which posts banners only when Jade isn't frontmost.
    private static func pollForNewMail() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(15 * 60))
            guard !Task.isCancelled, FeatureFlagsStore.notificationsEnabledSnapshot else { continue }
            _ = await DashboardDataManager.shared.refreshData(shouldSync: true)
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .macAppScrollIndicators()
                .environmentObject(authManager)
                .environmentObject(appearanceSettings)
                .preferredColorScheme(appearanceSettings.swiftUIColorScheme)
                .tint(appearanceSettings.resolvedPalette.accent)
                .appThemePalette(appearanceSettings.resolvedPalette)
                .task {
                    await AppLifecycleCloudSync.performStartupSync()
                }
                .onOpenURL { url in
                    _ = GIDSignIn.sharedInstance.handle(url)
                }
                .task {
                    await Self.pollForNewMail()
                }
        }
        .commands {
            CommandMenu("Go") {
                Button("Refresh") {
                    NotificationCenter.default.post(name: .macRefreshCurrentRootTab, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
                Divider()
                Button("Catch Up") {
                    NotificationCenter.default.post(name: .macSelectMailTool, object: "catchUp")
                }
                .keyboardShortcut("c", modifiers: .option)
                Button("Feed") {
                    NotificationCenter.default.post(name: .macSelectMailTool, object: "stories")
                }
                .keyboardShortcut("s", modifiers: .option)
                Button("Brief") {
                    NotificationCenter.default.post(name: .macSelectMailTool, object: "brief")
                }
                .keyboardShortcut("b", modifiers: .option)
            }
            CommandMenu("Account") {
                Button("Sign Out") {
                    authManager.logout()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            }
        }
    }
}
