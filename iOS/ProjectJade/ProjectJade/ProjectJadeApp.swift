//
//  ProjectJadeApp.swift
//  ProjectJade
//
//  Created by Ayser Choudhury on 11/7/25.
//

import SwiftUI
import BackgroundTasks
import GoogleSignIn
import ProjectJadeShared

struct AppEnvironment {
    let gmailService: GmailServiceProtocol
    let emailCache: EmailCacheProtocol
    let dashboardCache: DashboardCacheProtocol
    
    static let live = AppEnvironment(
        gmailService: GmailAPIService.shared,
        emailCache: EmailCache.shared,
        dashboardCache: DashboardCache.shared
    )
}

@main
struct ProjectJadeApp: App {
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var pushDelegate
    @StateObject private var authManager: AuthManager
    @StateObject private var appearanceSettings = AppearanceSettingsStore.shared
    @Environment(\.scenePhase) private var scenePhase
    
    init() {
        let environment = AppEnvironment.live
        _authManager = StateObject(
            wrappedValue: AuthManager(
                gmailService: environment.gmailService,
                emailCache: environment.emailCache,
                dashboardCache: environment.dashboardCache
            )
        )
        // Suppress WebKit console noise by setting environment variable
        // This reduces the RBS assertion errors and process termination messages
        setenv("OS_ACTIVITY_MODE", "disable", 1)
        
        // Configure Google Sign-In
        // Try GIDClientID first (preferred by Google Sign-In SDK), then fallback to GOOGLE_CLIENT_ID
        let clientID = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "GOOGLE_CLIENT_ID") as? String
        
        if let clientID = clientID, !clientID.isEmpty {
            GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
            logSuccess("Google Sign-In configured with Client ID: \(clientID)", category: "Auth")
        } else {
            logWarning("GIDClientID or GOOGLE_CLIENT_ID not found in Info.plist", category: "Auth")
        }
    }
    
    var body: some Scene {
        WindowGroup {
            rootView
            // Drag any list or scroll view to put the keyboard away; taps outside fields do too.
            .scrollDismissesKeyboard(.interactively)
            .environmentObject(authManager)
            .environmentObject(appearanceSettings)
            .preferredColorScheme(appearanceSettings.swiftUIColorScheme)
            .tint(appearanceSettings.resolvedPalette.accent)
            .appThemePalette(appearanceSettings.resolvedPalette)
            .background(appearanceSettings.resolvedPalette.primaryBackground)
            .task {
                await AppLifecycleCloudSync.performStartupSync()
                // Clean up old cached emails in background
                Task.detached(priority: .background) {
                    await EmailCache.shared.cleanupOldEmails(olderThanDays: 10)
                }
            }
            .onOpenURL { url in
                handleIncomingURL(url)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification)) { _ in
                KeyboardDismissal.installTapToDismiss()
            }
            .onReceive(NotificationCenter.default.publisher(for: .mailNotificationsDidChange)) { _ in
                MailBackgroundRefresh.schedule()
            }
            .onChange(of: scenePhase) { oldPhase, newPhase in
                if newPhase == .background {
                    Task { await AppLifecycleCloudSync.pushLocalStateOnly() }
                    MailBackgroundRefresh.schedule()
                }
                // Only refresh once per day when app comes to foreground
                if oldPhase != .active && newPhase == .active {
                    checkAndRefreshIfNeeded()
                }
            }
        }
        .backgroundTask(.appRefresh(MailNotificationService.backgroundRefreshIdentifier)) {
            await MailBackgroundRefresh.run()
        }
    }
    
    private func handleIncomingURL(_ url: URL) {
        if GIDSignIn.sharedInstance.handle(url) {
            return
        }
        // Handle OAuth callback
        if url.scheme == "projectjade" {
            if url.host == "account_connected" || url.query?.contains("account_connected=true") == true {
                // Account connected - user can manually refresh if needed
            }
        }
    }
    
    private func checkAndRefreshIfNeeded() {
        guard case .authenticated = authManager.sessionState else { return }
        Task {
            let snapshot = await DashboardDataManager.shared.loadCachedSnapshot()
            guard DashboardRefreshPolicy.shouldAutoSync(snapshot: snapshot, now: Date()) else { return }
            NotificationCenter.default.post(name: .appShouldRefreshData, object: nil)
        }
    }
    
    @ViewBuilder
    private var rootView: some View {
        switch authManager.sessionState {
        case .checking:
            SplashView()
        case .authenticated:
            mainAppView
        case .needsLogin:
            LoginView()
        }
    }
    
    @ViewBuilder
    private var mainAppView: some View {
        AdaptiveRootView()
            .task {
                // Signed in: ask for notifications the first time, and keep the daily reminder and checks scheduled.
                if await MailNotificationService.shared.prepareOnLaunch() {
                    MailBackgroundRefresh.schedule()
                }
            }
    }
}

/// iOS background app refresh: fetch mail and let `MailNotificationService` decide what to announce.
/// Only scheduled while notifications are on, so it costs nothing otherwise. No AI runs here.
/// Real-time mail: registers for (silent) remote notifications once the push relay is set up.
final class PushAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if PushRegistrationService.isConfigured {
            application.registerForRemoteNotifications()
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushRegistrationService.shared.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        logWarning("Remote notification registration failed: \(error.localizedDescription)", category: "Notifications")
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        Task { @MainActor in
            if application.applicationState == .active {
                // On screen: a full refresh keeps the lists current (no banners while the app is open).
                await PushRegistrationService.shared.handlePush()
            } else {
                // Woken in the background with ~30 seconds: a full sync can't finish, so only check for new mail.
                await MailNotificationService.shared.checkForNewMail()
            }
            completionHandler(.newData)
        }
    }
}

enum MailBackgroundRefresh {
    static func schedule() {
        let id = MailNotificationService.backgroundRefreshIdentifier
        guard FeatureFlagsStore.notificationsEnabledSnapshot else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: id)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            logWarning("Could not schedule background refresh: \(error.localizedDescription)", category: "Notifications")
        }
    }

    static func run() async {
        // Queue the next check first so a slow or cancelled run doesn't stop the chain.
        schedule()
        guard FeatureFlagsStore.notificationsEnabledSnapshot else { return }
        // A full refreshData can't finish in the ~30 seconds iOS allows here; check just the newest mail.
        await MailNotificationService.shared.checkForNewMail()
    }
}

extension Notification.Name {
    static let appShouldRefreshData = Notification.Name("AppShouldRefreshData")
}

struct SplashView: View {
    @EnvironmentObject private var appearanceSettings: AppearanceSettingsStore

    var body: some View {
        ZStack {
            appearanceSettings.resolvedPalette.primaryBackground.ignoresSafeArea()
            VStack(spacing: AppTheme.spacingMedium) {
                BrandedLogoView(size: 64)
                Text("Loading your inbox…")
                    .font(AppTheme.body)
                    .primaryText()
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: appearanceSettings.resolvedPalette.accent))
            }
        }
    }
}

struct OfflineBanner: View {
    var message: String?
    var retryAction: () -> Void
    
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppTheme.spacingSmall) {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundColor(AppTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Working offline")
                        .font(AppTheme.subheadline)
                        .primaryText()
                    if let message = message {
                        Text(message)
                            .font(AppTheme.caption)
                            .secondaryText()
                            .lineLimit(2)
                    }
                }
                Spacer()
                Button("Retry") {
                    retryAction()
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.accent)
            }
            .padding(AppTheme.spacingMedium)
            .background(AppTheme.secondaryBackground.opacity(0.95))
            Divider()
                .background(AppTheme.accent.opacity(0.5))
        }
        .shadow(color: Color.black.opacity(0.25), radius: 8, y: 4)
    }
}
